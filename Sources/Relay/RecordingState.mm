// One physical performance may feed several armed tracks. Only the render
// thread sees the tape until the main thread detaches it under render access.
struct Recording {
 TakeCapture capture;
 NSDictionary<NSString*,NSString*> *destinations=nil; // stable ID -> clip revision
 NSString *client=nil;
 unsigned bpm=0;
 double sampleRate=0;
 uint64_t length=0;
 unsigned initialDrops=0;
 bool ready=false;
};
static std::unique_ptr<Recording> recording;
static bool isRecording(){return engine.capture!=nullptr;}
static bool hasPendingTake(){return recording&&!isRecording();}
static unsigned recordedNotes(){
 if(!recording)return 0;
 auto &capture=recording->capture;
 return isRecording()?capture.strikes.load():capture.tape.count();
}
static void syncRecordingUI();
static void stopRecordingForTransport(RelayKey key);
static NSDictionary *recordingState(bool includeNotes=false){
 if(!recording)return @{@"state":@"idle"};
 auto &capture=recording->capture;
 auto &tape=capture.tape;
 NSMutableDictionary *result=[@{@"state":isRecording()?@"recording":@"pending",
    @"tracks":recording->destinations.allKeys,@"noteCount":@(recordedNotes()),
    @"failed":@(capture.failed.load()),@"client":recording->client?:NSNull.null} mutableCopy];
 if(hasPendingTake()&&recording->ready){
  result[@"startTick"]=@(tape.startTick());
  result[@"lengthTicks"]=@(recording->length);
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
