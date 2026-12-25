#include <optional>

// Main-thread launch intent, independent of the current transport cursor.
// Keep stable IDs and a repeat ordinal so edits, tempo and rate changes
// resolve against the current schedule when the producer presses Play.
struct ClipCue {
 enum Kind {None,Region,Midi,Source} kind=None;
 NSString *track=nil,*clip=nil;
 uint64_t repeat=0;

 std::optional<uint64_t> frame()const{
  if(kind==None)return {};
  for(unsigned i=0;i<engine.voices.size();++i){
   NSDictionary *row=engine.project.tracks[i];
   if(![row[@"id"] isEqual:track])continue;
   auto &voice=*engine.voices[i];
   if(kind==Source){
    if(voice.playing&&voice.length())return repeat*voice.length();
    return {};
   }
   if(kind==Region){
    auto &plan=voice.regions;
    NSArray *items=row[@"regions"];
    for(NSUInteger j=0;j<items.count&&j<plan.spans.size();++j)
     if([items[j][@"id"] isEqual:clip])return repeat*plan.loop+plan.spans[j].start;
    return {};
   }
   NSDictionary *lane=row[@"clip"];
   if(!hasMidi(lane))return {};
   uint64_t tick=[lane[@"loop"] boolValue]?repeat*[lane[@"bars"] unsignedLongLongValue]*BeatClock::bar:0;
   BeatClock clock{rate,double(engine.transport.bpm())};
   if(!clip&&!lane[@"placements"])return clock.frame(tick);
   for(NSDictionary *part in lane[@"placements"])
    if([part[@"id"] isEqual:clip])return clock.frame(tick+[part[@"startTick"] unsignedLongLongValue]);
   return {};
  }
  return {};
 }
};
static ClipCue clipCue;
