// A worker owns the unpublished project and sample buffers until its main-queue
// handoff. Only the main thread may touch the active document or install AUs.
static bool loadingSamples=false;
static double mediaReadMs,mediaDecodeMs,mediaPageMs,mediaInstallMs,mediaRefreshMs;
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
                         void (^install)(RelayProject *,SampleBatch &,NSDictionary *,CGFloat)){
 if(loadingSamples){alert(@"A sample import is already in progress.");return;}
 loadingSamples=true;
 activity.stringValue=imports?@"Loading samples…":@"Loading project…";
 const double sampleRate=rate;
 const CGFloat scale=std::max(1.,mainWindow.backingScaleFactor);
 const unsigned capacity=unsigned(ceil(NSHeight(scroll.contentView.bounds)/Layout::row));
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   auto batch=std::make_shared<SampleBatch>();
   RelayProject *next=nil;
   NSString *error=nil;
   NSDictionary *pages=nil;
   double start=CACurrentMediaTime(),decoded=start,rendered=start;
   @try{
    if(!imports)next=readProject(path);
    decoded=CACurrentMediaTime();
    *batch=loadSamples(imports?:next.tracks,sampleRate);
    rendered=CACurrentMediaTime();
    if(next)pages=initialPages(next,*batch,sampleRate,scale,capacity);
   }@catch(NSException *e){error=e.reason?:@"Could not load media";}
   double end=CACurrentMediaTime();
   dispatch_async(dispatch_get_main_queue(),^{
    loadingSamples=false;
    @try{
     if(error)require(false,error);
     if(!imports){
      mediaReadMs=(decoded-start)*1000;
      mediaDecodeMs=(rendered-decoded)*1000;
      mediaPageMs=(end-rendered)*1000;
      mediaInstallMs=mediaRefreshMs=0;
     }
     install(next,*batch,pages,scale);
    }@catch(NSException *e){
     activity.stringValue=@"Could not finish loading";
     alert(e.reason);
    }
   });
  }
 });
}
