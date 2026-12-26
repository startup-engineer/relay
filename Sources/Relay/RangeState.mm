// Transient main-thread state. A range can change without a document edit,
// so commands that refer to it also compare the selection token.
static NSDictionary *rangeSelection,*insertion,*selectedLanes,*clipBounds,*extensionAnchor;
static NSArray *selectedClips;
static NSString *selectionToken=NSUUID.UUID.UUIDString;
static bool hasSelection(){return rangeSelection||insertion||selectedClips.count;}
static void refreshRangeUI();
// The brace belongs to the transport. Its bounds stay in beats even while
// disabled. The Rust render cursor receives only the enabled frame window.
static NSDictionary *braceState(unsigned first,unsigned end,bool enabled,NSString *selection=nil){
 NSString *token=NSUUID.UUID.UUIDString;
 return @{@"id":token,@"selectionId":selection?:token,@"startTick":@(first),@"endTick":@(end),@"enabled":@(enabled)};
}
static NSDictionary *loopBrace=braceState(0,BeatClock::bar,false);
static NSDictionary *activeLoop(){return [loopBrace[@"enabled"] boolValue]?loopBrace:nil;}
static bool matchesLoop(NSString *token){
 auto loop=activeLoop();
 return [token isEqual:loop[@"id"]]||[token isEqual:loop[@"selectionId"]];
}
static void refreshBrace();
static void setBrace(unsigned first,unsigned end,bool enabled,NSString *selection,bool audition);
static void rebindLoopTempo(){
 if(!activeLoop())return;
 BeatClock clock{rate,double(engine.transport.bpm())};
 unsigned first=[loopBrace[@"startTick"] unsignedIntValue],end=[loopBrace[@"endTick"] unsignedIntValue];
 if(engine.transport.setLoop(clock.frame(first),clock.frame(end)))return;
 // A tempo increase may make a tiny window too short for the device.
 engine.transport.clearLoop();
 loopBrace=braceState(first,end,false);
 refreshBrace();
 showIssue(@"Loop too short at this tempo");
}
static void clearRange(){
 if(!hasSelection())return;
 if(selectedClips.count)clipCue={};
 rangeSelection=nil;insertion=nil;selectedClips=nil;selectedLanes=nil;clipBounds=nil;extensionAnchor=nil;
 selectionToken=NSUUID.UUID.UUIDString;
 refreshRangeUI();
}
static std::optional<uint64_t> selectionStart(){
 if(insertion)return BeatClock{rate,double(engine.transport.bpm())}.frame([insertion[@"tick"] unsignedIntValue]);
 if(!rangeSelection)return clipCue.frame();
 return BeatClock{rate,double(engine.transport.bpm())}.frame([rangeSelection[@"startTick"] unsignedLongLongValue]);
}
