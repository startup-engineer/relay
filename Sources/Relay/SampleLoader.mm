#include "RegionImport.h"
// A project and its decoded audio travel together until installation.
// The worker never reads the live document or touches AppKit views.
struct PreparedProject {
 RelayProject *project=nil;
 NSData *bytes=nil;
 SampleBatch samples;
 TrackGraph staged;
 double readMs=0,decodeMs=0;

 void read(NSString *path,double sampleRate){
  double start=CACurrentMediaTime();
  bytes=path?[NSData dataWithContentsOfFile:path]:nil;
  if([path.pathExtension.lowercaseString isEqual:@"json"])project=importRegions(bytes);
  else{
   NSDictionary *doc=bytes?[NSPropertyListSerialization propertyListWithData:bytes options:0 format:nil error:nil]:nil;
   project=path?[RelayProject read:doc]:[RelayProject new];
  }
  require(project!=nil,@"Invalid project");
  double decoded=CACurrentMediaTime();
  samples=loadSamples(project.tracks,sampleRate);
  readMs=(decoded-start)*1000;
  decodeMs=(CACurrentMediaTime()-decoded)*1000;
 }
};

static NSDictionary *workerStages=nil;
static bool loadingSamples=false;
using MediaCompletion=void (^)(NSException *);

// The worker owns the result exclusively until the main-queue handoff.
template<class Result>
static void loadMedia(NSString *message,void (^prepare)(Result &),void (^install)(Result &),MediaCompletion done=nil){
 if(!canStartImport()){if(done)done([NSException exceptionWithName:@"busy" reason:@"Import busy" userInfo:nil]);return;}
 loadingSamples=true;
 updateDeviceControls();
 activity.stringValue=message;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   auto result=std::make_shared<Result>();
   NSException *error=nil;
   uiStats=DesktopStats{};
   @try{prepare(*result);}
   @catch(NSException *e){error=e;}
   NSDictionary *timings=uiStats.stageStats();
   dispatch_async(dispatch_get_main_queue(),^{
    workerStages=timings;
    loadingSamples=false;
    updateDeviceControls();
    @try{
     if(error)@throw error;
     install(*result);
    }@catch(NSException *e){
     activity.stringValue=@"Could not finish loading";
     if(done)done(e);else alert(e.reason);
     return;
    }
    if(done)done(nil);
   });
  }
 });
}
