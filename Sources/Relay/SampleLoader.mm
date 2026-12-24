// A project and its decoded audio travel together until installation.
// The worker never reads the live document or touches AppKit views.
struct PreparedProject {
 RelayProject *project=nil;
 SampleBatch samples;
 double readMs=0,decodeMs=0;

 void read(NSString *path,double sampleRate){
  double start=CACurrentMediaTime();
  project=path?[RelayProject read:[NSDictionary dictionaryWithContentsOfFile:path]]:[RelayProject new];
  require(project!=nil,@"Invalid project");
  double decoded=CACurrentMediaTime();
  samples=loadSamples(project.tracks,sampleRate);
  readMs=(decoded-start)*1000;
  decodeMs=(CACurrentMediaTime()-decoded)*1000;
 }
};

static bool loadingSamples=false;

// The worker owns the result exclusively until the main-queue handoff.
template<class Result>
static void loadMedia(NSString *message,void (^prepare)(Result &),void (^install)(Result &)){
 if(!canStartImport())return;
 loadingSamples=true;
 updateDeviceControls();
 activity.stringValue=message;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   auto result=std::make_shared<Result>();
   NSString *error=nil;
   @try{prepare(*result);}
   @catch(NSException *e){error=e.reason?:@"Could not load media";}
   dispatch_async(dispatch_get_main_queue(),^{
    loadingSamples=false;
    updateDeviceControls();
    @try{
     if(error)require(false,error);
     install(*result);
    }@catch(NSException *e){
     activity.stringValue=@"Could not finish loading";
     alert(e.reason);
    }
   });
  }
 });
}
