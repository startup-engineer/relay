// A worker owns the unpublished project and sample buffers until its main-queue
// handoff. Only the main thread may touch the active document or install AUs.
static bool loadingSamples=false;
static double mediaReadMs,mediaDecodeMs,mediaInstallMs,mediaRefreshMs;
static void installProject(RelayProject *next,SampleBatch &batch,uint64_t expectedRevision){
 require(expectedRevision==documentRevision,@"The session changed during loading. Open the project again to continue.");
 double start=CACurrentMediaTime();
 engine.replaceProject(next,&batch);
 mediaInstallMs=(CACurrentMediaTime()-start)*1000;
 ++documentRevision;
}
static RelayProject *readProject(NSString *path){
 RelayProject *next=path?[RelayProject read:[NSDictionary dictionaryWithContentsOfFile:path]]:[RelayProject new];
 require(next!=nil,@"Invalid project");
 return next;
}
static void prepareMedia(NSString *path,NSArray<NSDictionary *> *imports,
                         void (^install)(RelayProject *,SampleBatch &)){
 if(loadingSamples){alert(@"A sample import is already in progress.");return;}
 loadingSamples=true;
 activity.stringValue=imports?@"Loading samples…":@"Loading project…";
 const double sampleRate=rate;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   auto batch=std::make_shared<SampleBatch>();
   RelayProject *next=nil;
   NSString *error=nil;
   double start=CACurrentMediaTime(),decoded=start;
   @try{
    if(!imports)next=readProject(path);
    decoded=CACurrentMediaTime();
    *batch=loadSamples(imports?:next.tracks,sampleRate);
   }@catch(NSException *e){error=e.reason?:@"Could not load media";}
   double end=CACurrentMediaTime();
   dispatch_async(dispatch_get_main_queue(),^{
    loadingSamples=false;
    @try{
     if(error)require(false,error);
     if(!imports){
      mediaReadMs=(decoded-start)*1000;
      mediaDecodeMs=(end-decoded)*1000;
      mediaInstallMs=mediaRefreshMs=0;
     }
     install(next,*batch);
    }@catch(NSException *e){
     activity.stringValue=@"Could not finish loading";
     alert(e.reason);
    }
   });
  }
 });
}
