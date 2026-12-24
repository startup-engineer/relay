// Only immutable requests and unpublished buffers cross the queue boundary.
// Keep project installation, track identity and AU setup on the main thread.
static bool loadingSamples=false;
static void installProject(RelayProject *next,SampleBatch &batch,uint64_t expectedRevision){
 require(expectedRevision==documentRevision,@"The session changed during loading. Open the project again to continue.");
 engine.replaceProject(next,&batch);
 ++documentRevision;
}
static void prepareSamples(NSArray<NSDictionary *> *tracks,void (^install)(SampleBatch &)){
 if(loadingSamples){alert(@"A sample import is already in progress.");return;}
 loadingSamples=true;
 activity.stringValue=@"Loading samples…";
 const double sampleRate=rate;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   auto batch=std::make_shared<SampleBatch>();
   NSString *error=nil;
   @try{*batch=loadSamples(tracks,sampleRate);}
   @catch(NSException *e){error=e.reason?:@"Could not decode samples";}
   dispatch_async(dispatch_get_main_queue(),^{
    loadingSamples=false;
    @try{
     if(error)require(false,error);
     install(*batch);
    }@catch(NSException *e){
     activity.stringValue=@"Could not finish loading";
     alert(e.reason);
    }
   });
  }
 });
}
