// Transient main-thread state. A range can change without a document edit,
// so commands that refer to it also compare the selection token.
static NSDictionary *rangeSelection;
static void refreshRangeUI();
static NSDictionary *auditionLoop;
static void clearAudition(){
 if(!auditionLoop)return;
 engine.transport.clearLoop();
 auditionLoop=nil;
 refreshRangeUI();
}
static void clearRange(){
 if(!rangeSelection)return;
 rangeSelection=nil;
 refreshRangeUI();
}
static std::optional<uint64_t> selectionStart(){
 if(!rangeSelection)return clipCue.frame();
 return BeatClock{rate,double(engine.transport.bpm())}.frame([rangeSelection[@"startTick"] unsignedLongLongValue]);
}
