#include <optional>

// Main-thread launch intent, independent of the current transport cursor.
// Keep stable IDs so edits, tempo and rate changes
// resolve against the current schedule when the producer presses Play.
struct ClipCue {
 enum Kind {None,Region,Midi,Source} kind=None;
 NSString *track=nil,*clip=nil;

 std::optional<uint64_t> frame()const{
  if(kind==None)return {};
  for(unsigned i=0;i<engine.voices.size();++i){
   NSDictionary *row=engine.project.tracks[i];
   if(![row[@"id"] isEqual:track])continue;
   auto &voice=*engine.voices[i];
   if(kind==Source){
    if(voice.playing&&voice.length())return 0;
    return {};
   }
   if(kind==Region){
    auto &plan=voice.regions;
    NSArray *items=row[@"regions"];
    for(NSUInteger j=0;j<items.count&&j<plan.spans.size();++j)
     if([items[j][@"id"] isEqual:clip])return plan.spans[j].start;
    return {};
   }
   NSDictionary *lane=row[@"clip"];
   if(!hasMidi(lane))return {};
   BeatClock clock{rate,double(engine.transport.bpm())};
   if(!clip&&!lane[@"placements"])return 0;
   for(NSDictionary *part in lane[@"placements"])
    if([part[@"id"] isEqual:clip])return clock.frame([part[@"startTick"] unsignedLongLongValue]);
   return {};
  }
  return {};
 }
};
static ClipCue clipCue;
