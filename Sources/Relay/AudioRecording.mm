// Control-thread lifecycle. The mixer borrows only AudioPass. Device access,
// file creation, draining, decoding and region publication never run in render.
static bool audioArmed(){
 for(unsigned i=0;i<engine.voices.size();i++)
  if(trackArmed(i)&&engine.voices[i]->route.feed!=AudioFeed::Midi)return true;
 return false;
}

static void audioReady(MediaCompletion done,NSException *error){
 if(error)showIssue(error.reason);
 [header syncMode];
 syncRecordingUI();
 if(done)done(error);
}

static void startAudio(NSDictionary *q,NSString *client,MediaCompletion done){
 expect(!recording&&canStartImport()&&!mainWindow.attachedSheet,@"busy",@"Finish the current operation first");
 if(q[@"loopId"])expect([q[@"loopId"] isEqual:auditionLoop[@"selectionId"]],@"conflict",@"Read range-state again");
 require(!q[@"mode"],@"Audio recording replaces covered audio. MIDI overdub modes require MIDI tracks.");
 require(engine.audio.retry(),@"Audio output unavailable");
 auto take=std::make_unique<Recording>();
 take->client=client;
 take->working=true;
 take->mode=@"replace";
 take->hz=unsigned(lround(rate));
 auto pass=take->audio=std::make_shared<AudioPass>();
 BeatClock clock{rate,double(engine.transport.bpm())};
 if(auditionLoop){
  pass->loopStart=clock.frame([auditionLoop[@"startTick"] unsignedIntValue]);
  pass->loopEnd=clock.frame([auditionLoop[@"endTick"] unsignedIntValue]);
  require(pass->loopEnd<=rate*MediaLimits::arrangementSeconds,@"Loop exceeds the audio arrangement");
 }else require(engine.transport.position()<rate*MediaLimits::arrangementSeconds,@"Move the playhead inside the first hour");
 NSString *folder=currentPath.length?[currentPath.stringByDeletingPathExtension stringByAppendingString:@" Media"]:
  [NSHomeDirectory() stringByAppendingPathComponent:@"Music/Relay"];
 folder=[folder stringByAppendingPathComponent:@"Recorded"];
 NSMutableDictionary *paths=[NSMutableDictionary dictionary];
 NSMutableArray *rows=[NSMutableArray array];
 for(unsigned i=0;i<engine.voices.size();i++){
  auto &v=*engine.voices[i];
  if(!v.armed)continue;
  require(v.route.feed!=AudioFeed::Midi,@"Record audio and MIDI in separate takes");
  require(!v.playing,@"Turn off the source loop before recording audio");
  if(v.route.external())expect(engine.deviceInput.available()&&!engine.deviceInput.failed(),@"audio_unavailable",
                               @"Enable audio input in the track menu or choose Resampling");
  NSNumber *feed=@(unsigned(v.route.feed));
  if(!paths[feed])paths[feed]=[folder stringByAppendingPathComponent:
    [NSString stringWithFormat:@"Take-%@.wav",NSUUID.UUID.UUIDString]];
  [rows addObject:@{@"track":engine.project.tracks[i][@"id"],@"path":paths[feed],
                    @"laneRevision":@(v.laneRevision),@"source":feedName(v.route.feed)}];
 }
 require(rows.count,@"Arm an audio track first");
 take->files=[rows copy];
 recording=std::move(take);
 const auto revision=documentRevision;
 const auto hz=recording->hz;
 syncRecordingUI();
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  NSError *error=nil;
  bool ok=[NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&error];
  for(NSNumber *key in paths)if(ok)
   ok=pass->startStream(AudioFeed(key.unsignedIntValue),[paths[key] fileSystemRepresentation],hz);
  dispatch_async(dispatch_get_main_queue(),^{
   @try{
    expect(ok,@"media_error",error.localizedDescription?:@"Cannot create audio recording");
    checkRevision(revision);
    expect(!q[@"loopId"]||[q[@"loopId"] isEqual:auditionLoop[@"selectionId"]],@"conflict",@"Loop changed during setup");
    require(pass->loopStart==clock.frame([auditionLoop[@"startTick"] unsignedIntValue])&&
            pass->loopEnd==clock.frame([auditionLoop[@"endTick"] unsignedIntValue]),@"Loop changed during setup");
    publishArrangement([&]() noexcept {
     engine.audioPass=pass.get();
     auto pos=engine.transport.position();
     if(pass->loopEnd&&(pos<pass->loopStart||pos>=pass->loopEnd))engine.transport.playFrom(pass->loopStart);
     else if(!engine.transport.running())engine.transport.play();
    });
    recording->working=false;
    ++documentRevision;
   }@catch(NSException *e){
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{pass->cancel();});
    recording.reset();
    audioReady(done,e);return;
   }
   audioReady(done,nil);
  });
 });
}

static void commitAudio(NSDictionary *q,bool initial){
 auto &take=*recording;
 auto &pass=*take.audio;
 expect(take.ready,@"capture_failed",@"Audio was incomplete. Check recorded files before discarding the take.");
 if(initial)for(NSDictionary *row in take.files){
  auto &v=*engine.voices[trackIndex(row)];
  expect(v.laneRevision==[row[@"laneRevision"] unsignedLongLongValue],@"conflict",@"Audio lane changed. Review before retrying.");
 }
 uint64_t start=pass.start;
 bool relocate=q[@"startTick"]||[q[@"atCursor"] boolValue];
 if(q[@"startTick"]){
  require(!q[@"atCursor"]&&integerIn(q[@"startTick"],0,UINT32_MAX),@"Choose one valid position");
  start=BeatClock{rate,double(engine.transport.bpm())}.frame([q[@"startTick"] unsignedIntValue]);
 }else if(q[@"atCursor"]){
  require(clipFlag(q[@"atCursor"]),@"Expected boolean atCursor");
  if(relocate)start=engine.transport.position();
 }
 if(relocate)for(NSDictionary *row in take.files){
  auto &lane=engine.voices[trackIndex(row)]->regions;
  for(auto &part:lane.spans)
   require(start>=part.end||start+pass.length.load()<=part.start,@"Move the cursor to an empty interval");
 }
 placeAudioTake(take.files,take.assets,start,pass.length.load(),take.hz,
                relocate?0:pass.loopStart,relocate?0:pass.loopEnd,take.client);
 take.assets=nil;
 lastRecording=std::move(recording);
}

// During compensation the transport may already be stopped. Keep receiving
// only the missing input frames, bounded by a timeout if the device stalls.
static void drainAudio(MediaCompletion done,double deadline){
 auto pass=recording->audio;
 bool timeout=CACurrentMediaTime()>=deadline;
 if(!pass->drained&&!pass->failed&&!timeout){
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_MSEC),dispatch_get_main_queue(),^{drainAudio(done,deadline);});
  return;
 }
 @try{publishArrangement([&]() noexcept {engine.audioPass=nullptr;});}
 @catch(NSException *e){
  recording->working=false;
  audioReady(done,e);return;
 }
 unsigned hz=recording->hz;
 NSArray *rows=recording->files;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  NSException *error=nil;
  NSMutableDictionary *assets=[NSMutableDictionary dictionary];
  @try{
   if(!pass->length&&!pass->failed&&pass->drained)pass->cancel();
   else{
    expect(pass->finish(),@"capture_failed",@"Recording interrupted. Check the input and available disk space.");
    for(NSDictionary *row in rows){
     NSString *path=row[@"path"];
     if(!assets[path])assets[path]=decodeRegionSource(path,hz);
    }
   }
  }@catch(NSException *e){error=e;}
  dispatch_async(dispatch_get_main_queue(),^{
   ++documentRevision;
   recording->working=false;
   @try{
    if(error){pass->failed=true;@throw error;}
    if(!pass->length)recording.reset();
    else{
     recording->ready=true;
     recording->assets=assets;
     commitAudio(nil,true);
    }
   }@catch(NSException *e){audioReady(done,e);return;}
   audioReady(done,nil);
  });
 });
}

static void finishAudio(RelayKey key,MediaCompletion done){
 auto *pass=recording->audio.get();
 publishArrangement([&]() noexcept {
  pass->stopping=true;
  bool complete=true;
  for(unsigned i=0;i<pass->count;i++)complete&=pass->streams[i].writer.frames()==pass->length.load();
  if(complete)pass->drained=true;
  if(key==RelayKey::Pause)engine.transport.pause();
  if(key==RelayKey::Stop)engine.transport.stop();
 });
 recording->working=true;
 ++documentRevision;
 syncRecordingUI();
 drainAudio(done,CACurrentMediaTime()+1);
}

static void pollAudioInput(){
 if(engine.deviceInput.failed()){
  engine.deviceInput.close();
  ++documentRevision;
  showIssue(@"Audio input disconnected or dropped frames. Enable input again.");
  syncRecordingUI();
 }
 if(!recording||!recording->audio||recording->working||!engine.audioPass)return;
 auto &p=*recording->audio;
 if(p.failed||p.drained)stopRecordingForTransport(RelayKey::Record);
}
