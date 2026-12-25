#include "TakePlacement.h"

static void startRecording(NSString *client){
 expect(!recording,@"busy",@"Finish or discard the current take first");
 require(!auditionLoop,@"Turn off range loop before recording a linear take");
 expect(canStartImport()&&!mainWindow.attachedSheet,@"busy",@"Wait for loading or file selection");
 NSMutableDictionary *destinations=[NSMutableDictionary dictionary];
 for(unsigned i=0;i<engine.voices.size();++i)if(trackArmed(i))
  destinations[engine.project.tracks[i][@"id"]]=engine.voices[i]->revision;
 require(destinations.count,@"Arm a MIDI instrument or sampler first");
 expect(engine.audio.retry(),@"audio_unavailable",@"Could not restart audio");
 auto next=std::make_unique<Recording>();
 next->destinations=[destinations copy];next->client=client;
 next->initialDrops=input.drops.load();
 next->bpm=engine.transport.bpm();next->sampleRate=rate;
 require(next->capture.tape.begin(rate,next->bpm,0),@"Unable to prepare MIDI take");
 auto *capture=&next->capture;
 publishArrangement([&]() noexcept {
  engine.capture=capture;
  if(!engine.transport.running())engine.transport.play();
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
 auto parts=TakePlacement::segments(tape,start,take.length);
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 for(NSString *key in take.destinations){
  unsigned i=trackIndex(@{@"track":key});
  if(initial)expect([take.destinations[key] isEqual:engine.voices[i]->revision],@"conflict",
                    @"MIDI changed while recording. Review the destination and retry.");
  changes[key]=@{@"clip":TakePlacement::lane(engine.project.tracks[i],parts)};
 }
 commitRange(changes,{take.client},true);
 recording.reset();
}

static void finishRecording(RelayKey transport=RelayKey::Record){
 detachRecording(transport);
 auto &take=*recording;
 auto &capture=take.capture;
 if(!capture.started){recording.reset();return;}
 take.ready=!capture.failed.load()&&take.initialDrops==input.drops.load()&&capture.tape.finish(capture.endFrame);
 if(!take.ready)capture.failed=true;
 if(take.ready&&!capture.tape.count()){recording.reset();return;}
 if(take.ready){
  BeatClock clock{take.sampleRate,double(take.bpm)};
  take.length=uint64_t(llround(clock.tick(capture.endFrame)))-capture.tape.startTick();
 }
 commitRecording(nil,true);
}

static void stopRecordingForTransport(RelayKey key){
 @try{finishRecording(key);}
 @catch(NSException *e){showIssue(e.reason);}
 syncRecordingUI();
}
static NSDictionary *recordCommand(NSDictionary *q,NSString *client){
 NSString *op=q[@"op"];
 bool retry=[op isEqual:@"record-commit"];
 checkFields(q,retry?@[@"atCursor",@"startTick"]:@[]);
 require(!q[@"track"],@"Use track-arm to choose recording destinations");
 @try{
  if([op isEqual:@"record-start"])startRecording(client);
  else if([op isEqual:@"record-cancel"]){
   require(recording!=nullptr,@"No take to discard");
   if(isRecording())detachRecording();else ++documentRevision;
   recording.reset();
  }else if(retry){
   require(hasPendingTake(),@"No pending take");
   commitRecording(q,false);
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
