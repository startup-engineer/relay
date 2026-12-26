// Timed control-thread edits on 2,000 placements. No audio device or host.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
template<class F> void timing(int run,const char *action,F f){
 auto t=CACurrentMediaTime();f();
 if(run>=0)printf("%d %s %.6f\n",run,action,1000*(CACurrentMediaTime()-t));
}
int main(int argc,char**argv){@autoreleasepool{
 [NSApplication sharedApplication];
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 engine.setBpm(120);
 engine.project.arrangement=linearArrangement(48000);
 const unsigned count=125,tracks=16,ticks=count*BeatClock::bar;
 for(unsigned i=0;i<tracks;++i){
  SampleData sample;
  sample.pcm.resize(96000);
  sample.waveform.build(sample.pcm);
  engine.addTrack(i%2?@"relay:midi":@"fixture.wav",i%2?@"midi":@"sample",i%2?nullptr:&sample);
  NSMutableArray *parts=[NSMutableArray array];
  for(unsigned j=0;j<count;++j){
   NSString *key=[NSString stringWithFormat:@"placement%u-%u",i,j];
   if(i%2)[parts addObject:@{@"id":key,@"name":@"MIDI",@"startTick":@(j*BeatClock::bar),@"bars":@1,@"enabled":@YES,@"notes":@[@{@"tick":@80,@"duration":@200,@"key":@52,@"velocity":@95}]}];
   else [parts addObject:@{@"id":key,@"name":@"Audio",@"startFrame":@(j*96000),@"lengthFrames":@24000,@"sourceOffsetFrames":@48}];
  }
  if(i%2)engine.setClip(i,@{@"loop":@NO,@"enabled":@YES,@"bars":@(count),@"placements":parts});
  else{
   assert(([engine.project update:i values:@{@"regions":parts,@"loopEnabled":@NO}]));
   auto &v=*engine.voices[i];
   v.regions=compileRegions(parts,engine.project.arrangement,rate,v.length());
  }
 }
 [studio buildWindow];
 NSArray *ids=[engine.project.tracks valueForKey:@"id"];
 NSDictionary *before=engine.project.document;
 auto check=[&](unsigned mult){
  for(unsigned i=0;i<tracks;i++){
   NSDictionary *row=engine.project.tracks[i];
   assert([(i%2?row[@"clip"][@"placements"]:row[@"regions"]) count]==mult*count);
  }
 };
 auto selectAll=[&]{rangeGesture(ids,0,ticks,0);};
 for(int run=-2;run<(argc>1?atoi(argv[1]):7);run++){@autoreleasepool{
  timing(run,"select",selectAll);
  timing(run,"rangeDup",[]{ArrangementEdit::execute(@"duplicate");});check(2);
  timing(run,"undo",[]{replayEdit(false);});assert([before isEqual:engine.project.document]);history.reset();
  selectAll();
  timing(run,"copy",[]{ArrangementEdit::execute(@"copy");});check(1);
  auto dest=pointAt(ids.firstObject,ticks);
  timing(run,"paste",[&]{ArrangementEdit::execute(@"paste",nil,dest);});check(2);
  replayEdit(false);assert([before isEqual:engine.project.document]);history.reset();
  selectAll();
  timing(run,"cut",[]{ArrangementEdit::execute(@"cut");});check(0);
  replayEdit(false);assert([before isEqual:engine.project.document]);history.reset();
 }}
 engine.shutdown();
 return 0;
}}
