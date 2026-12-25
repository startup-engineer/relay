// One physical performance may feed several armed tracks. Only the render
// thread sees the tape until the main thread detaches it under render access.
// Session preference. Freeze the mode and loop bounds in each take so
// late edits and retries cannot reinterpret already captured events.
static NSString *recordMode=@"replace";
struct Recording {
 NSString *mode=nil;
 unsigned loopStart=0,loopEnd=0;
 TakeCapture capture;
 NSDictionary<NSString*,NSString*> *destinations=nil; // stable ID -> clip revision
 NSString *client=nil;
 unsigned initialDrops=0;
 bool ready=false;
};
static std::unique_ptr<Recording> recording;
// Retain one finalized performance for pass recovery without retaining a
// transport or any track, media or plug-in objects.
static std::unique_ptr<Recording> lastRecording;
static bool isRecording(){return engine.capture!=nullptr;}
static bool hasPendingTake(){return recording&&!isRecording();}
static unsigned recordedNotes(){
 if(!recording)return 0;
 auto &capture=recording->capture;
 return isRecording()?capture.strikes.load():capture.tape.count();
}
static void syncRecordingUI();
static void stopRecordingForTransport(RelayKey key);
static NSDictionary *takeState(const Recording &take,bool active,bool includeNotes){
 auto &capture=take.capture;
 auto &tape=capture.tape;
 NSMutableDictionary *result=[@{@"mode":take.mode,
    @"loop":take.loopEnd?(id)@{@"startTick":@(take.loopStart),@"endTick":@(take.loopEnd)}:NSNull.null,
    @"tracks":take.destinations.allKeys,@"noteCount":@(active?capture.strikes.load():tape.count()),
    @"monitorOverload":@(capture.replay.overloaded()),@"failed":@(capture.failed.load()),@"client":take.client?:NSNull.null} mutableCopy];
 if(active)result[@"pass"]=@(capture.pass.load());
 if(!active&&take.ready){
  result[@"startTick"]=@(tape.startTick());
  result[@"lengthTicks"]=@(tape.lengthTicks());
  result[@"passes"]=@(tape.passes());
  result[@"merged"]=@(tape.merged());result[@"trimmed"]=@(tape.trimmed());
  if(includeNotes){
   NSMutableArray *notes=[NSMutableArray arrayWithCapacity:tape.count()];
   for(unsigned i=0;i<tape.count();i++){
    auto n=tape.notes()[i];
    [notes addObject:@{@"tick":@(n.tick),@"duration":@(n.duration),@"key":@(n.key),@"velocity":@(n.velocity)}];
   }
   result[@"notes"]=notes;
  }
 }
 return result;
}

static NSDictionary *recordingState(bool includeNotes=false){
 if(!recording)return @{@"state":@"idle",@"mode":recordMode};
 NSMutableDictionary *result=[takeState(*recording,isRecording(),includeNotes) mutableCopy];
 result[@"state"]=isRecording()?@"recording":@"pending";
 return result;
}
