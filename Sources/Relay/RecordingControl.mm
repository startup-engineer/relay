#include "TakePlacement.h"
#include "TakeMerge.h"
#include "AudioRecording.mm"

static NSString *checkedRecordMode(NSDictionary *q){
 NSString *value=textField(q,@"mode");
 require([@[@"overdub",@"replace",@"protect"] containsObject:value],@"Choose overdub, replace or protect");
 return value;
}

static void startRecording(NSDictionary *q,NSString *client){
 expect(!recording,@"busy",@"Finish or discard the current take first");
 NSString *mode=q[@"mode"]?checkedRecordMode(q):recordMode;
 require(!auditionLoop||![mode isEqual:@"protect"],@"Choose overdub or replace to record a loop");
 if(q[@"loopId"])expect([q[@"loopId"] isEqual:auditionLoop[@"selectionId"]],@"conflict",@"Read range-state again");
 expect(canStartImport()&&!mainWindow.attachedSheet,@"busy",@"Wait for loading or file selection");
 NSMutableDictionary *destinations=[NSMutableDictionary dictionary];
 for(unsigned i=0;i<engine.voices.size();++i)if(trackArmed(i))
  destinations[engine.project.tracks[i][@"id"]]=engine.voices[i]->revision;
 require(destinations.count,@"Arm a MIDI instrument or sampler first");
 expect(engine.audio.retry(),@"audio_unavailable",@"Could not restart audio");
 auto next=std::make_unique<Recording>();
 next->destinations=[destinations copy];next->client=client;
 next->initialDrops=input.drops.load();
 require(next->capture.tape.begin(rate,engine.transport.bpm(),0),@"Unable to prepare MIDI take");
 next->mode=mode;
 auto *capture=&next->capture;
 BeatClock clock{rate,double(engine.transport.bpm())};
 if(auditionLoop){
  next->loopStart=[auditionLoop[@"startTick"] unsignedIntValue];
  next->loopEnd=[auditionLoop[@"endTick"] unsignedIntValue];
  require(capture->tape.setLoop(next->loopStart,next->loopEnd),@"Invalid MIDI recording loop");
 }
 auto from=clock.frame(next->loopStart),to=clock.frame(next->loopEnd);
 capture->replace=[mode isEqual:@"replace"];
 if(to&&[mode isEqual:@"overdub"])
  require(capture->prepareReplay(to-from),@"Unable to prepare overdub monitoring");
 publishArrangement([&]() noexcept {
  engine.capture=capture;
  auto cursor=engine.transport.position();
  if(to&&(cursor<from||cursor>=to))engine.transport.playFrom(from);
  else if(!engine.transport.running())engine.transport.play();
 });
 recording=std::move(next);
 ++documentRevision;
 [header syncMode];
}

static void detachRecording(RelayKey transport=RelayKey::Record){
 // Stop the tape and the clock at one render boundary. Conversion can then
 // take as long as necessary without advancing a paused playhead.
 publishArrangement([&]() noexcept {
  engine.capture=nullptr;
  if(transport==RelayKey::Pause)engine.transport.pause();
  if(transport==RelayKey::Stop)engine.transport.stop();
 });
 ++documentRevision;
}

static void commitRecording(NSDictionary *q,bool initial){
 auto &take=*recording;
 expect(take.ready,@"capture_failed",@"MIDI input dropped or the take exceeded its limits. Discard the incomplete take.");
 auto &tape=take.capture.tape;
 uint64_t start=tape.startTick();
 if(q[@"startTick"]){
  require(integerIn(q[@"startTick"],0,UINT32_MAX)&&!q[@"atCursor"],@"Choose one valid take position");
  start=[q[@"startTick"] unsignedIntValue];
 }else if(q[@"atCursor"]){
  require(clipFlag(q[@"atCursor"]),@"Expected boolean atCursor");
  if([q[@"atCursor"] boolValue])
   start=llround(BeatClock{rate,double(engine.transport.bpm())}.tick(engine.transport.position()));
 }
 // Relocating a pending performance writes every pass in order into
 // empty space. Never apply replace to a different range implicitly.
 bool protect=[take.mode isEqual:@"protect"]||q[@"startTick"]||[q[@"atCursor"] boolValue];
 NSArray *parts=protect?TakePlacement::segments(tape,start,tape.lengthTicks()):nil;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 for(NSString *key in take.destinations){
  unsigned i=trackIndex(@{@"track":key});
  if(initial)expect([take.destinations[key] isEqual:engine.voices[i]->revision],@"conflict",
                    @"MIDI changed while recording. Review the destination and retry.");
  NSDictionary *row=engine.project.tracks[i];
  NSDictionary *lane=protect?TakePlacement::lane(row,parts):
    TakeMerge::lane(row,tape,start,tape.lengthTicks(),take.loopStart,take.loopEnd,[take.mode isEqual:@"overdub"]);
  if(lane!=row[@"clip"]&&![lane isEqual:row[@"clip"]])changes[key]=@{@"clip":lane?:NSNull.null};
 }
 if(changes.count)commitRange(changes,{take.client},true);
 else ++documentRevision;
 lastRecording=std::move(recording);
}

static void finishRecording(RelayKey transport=RelayKey::Record){
 detachRecording(transport);
 auto &take=*recording;
 auto &capture=take.capture;
 if(!capture.started&&!capture.failed.load()){recording.reset();return;}
 take.ready=!capture.failed.load()&&take.initialDrops==input.drops.load()&&capture.tape.finish(capture.endFrame);
 if(!take.ready)capture.failed=true;
 if(take.ready&&!capture.tape.count()){recording.reset();return;}
 commitRecording(nil,true);
}

static void stopRecordingForTransport(RelayKey key){
 @try{
  if(recording->audio)finishAudio(key,nil);
  else finishRecording(key);
 }
 @catch(NSException *e){showIssue(e.reason);}
 syncRecordingUI();
}
static NSDictionary *recordCommand(NSDictionary *q,NSString *client){
 NSString *op=q[@"op"];
 bool retry=[op isEqual:@"record-commit"];
 bool start=[op isEqual:@"record-start"],mode=[op isEqual:@"record-mode"];
 checkFields(q,retry?@[@"atCursor",@"startTick"]:start?@[@"mode",@"loopId"]:mode?@[@"mode"]:@[]);
 require(!q[@"track"],@"Use track-arm to choose recording destinations");
 expect(!recording||!recording->working,@"busy",@"Wait for audio file processing");
 if(start&&audioArmed()){
  expect(!recording,@"busy",@"Finish or discard the current take first");
  return scheduleOperation(op,client,^(MediaCompletion done){startAudio(q,client,done);});
 }
 if([op isEqual:@"record-stop"]&&isRecording()&&recording->audio){
  return scheduleOperation(op,client,^(MediaCompletion done){
   require(isRecording()&&recording->audio,@"Recording already ended");
   finishAudio(RelayKey::Record,done);
  });
 }
 @try{
  if(mode){
   expect(!recording,@"busy",@"Finish the current take before changing recording mode");
   NSString *value=checkedRecordMode(q);
   if(![recordMode isEqual:value]){recordMode=[value copy];++documentRevision;}
  }else if(start)startRecording(q,client);
  else if([op isEqual:@"record-cancel"]){
   require(recording!=nullptr,@"No take to discard");
   if(recording->audio){
    auto pass=recording->audio;
    publishArrangement([&]() noexcept {engine.audioPass=nullptr;});
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{pass->cancel();});
    ++documentRevision;
   }else if(isRecording())detachRecording();else ++documentRevision;
   recording.reset();
  }else if(retry){
   require(hasPendingTake(),@"No pending take");
   if(recording->audio)commitAudio(q,false);else commitRecording(q,false);
  }else{
   require(isRecording(),@"No recording in progress");
   finishRecording();
  }
 }@catch(NSException *e){
  if(!hasPendingTake())@throw;
  NSMutableDictionary *failure=[controlError(e) mutableCopy];
  failure[@"revision"]=projectRevision();
  failure[@"recording"]=recordingState();
  return failure;
 }@finally{syncRecordingUI();}
 return readProject();
}
