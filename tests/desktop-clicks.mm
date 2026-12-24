// Actual AppKit targets in an offscreen window. No output device or host IPC.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
#include <chrono>

static RelayButton *findKey(NSView *parent,RelayKey role,int tag=-1){
 for(NSView *child in parent.subviews){
  if([child isKindOfClass:RelayButton.class]){
   auto key=(RelayButton*)child;
   if(key.role==role&&(tag<0||key.tag==tag))return key;
  }
  if(auto key=findKey(child,role,tag))return key;
 }
 return nil;
}
static void press(RelayButton *key){
 assert(key);
 if(key.role!=RelayKey::Action)key.state=!key.state;
 assert([NSApp sendAction:key.action to:key.target from:key]);
}
int main(){@autoreleasepool{
 [NSApplication sharedApplication];
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 for(int i=0;i<8;++i){
  SampleData silence;
  silence.pcm.resize(96000);
  silence.waveform.build(silence.pcm);
  engine.addTrack(@"offline.wav",@"sample",&silence);
 }
 buildWindow();
 auto rows=scroll.documentView;
 auto play=findKey(mainWindow.contentView,RelayKey::Play);
 auto pause=findKey(mainWindow.contentView,RelayKey::Pause);
 auto stop=findKey(mainWindow.contentView,RelayKey::Stop);
 [scroll.contentView scrollToPoint:NSMakePoint(0,52)];
 auto before=scroll.documentVisibleRect;
 assert(before.origin.y>0);
 auto attack=findKey(editorPanel,RelayKey::Mode,2);
 press(attack);
 using Clock=std::chrono::steady_clock;
 std::vector<double> times;
 for(int i=0;i<500;i++){@autoreleasepool{
  auto start=Clock::now();
  press(play);
  assert(engine.transport.running()&&play.state&&!pause.state);
  engine.transport.advance(512);
  press(pause);
  assert(!engine.transport.running()&&pause.state&&!play.state);
  engine.transport.advance(512);
  times.push_back(std::chrono::duration<double,std::micro>(Clock::now()-start).count());
  assert(rows==scroll.documentView&&NSEqualRects(before,scroll.documentVisibleRect)&&attack.state);
 }}
 press(stop);engine.transport.advance(512);assert(!engine.transport.position());
 auto loop=findKey(rows,RelayKey::Action,1);
 press(loop);assert(engine.voices[1]->playing&&[loop.title isEqual:@"Loop on"]);
 press(loop);assert(!engine.voices[1]->playing);
 press(findKey(rows,RelayKey::Mute,2));assert(engine.voices[1]->mix.mute);
 press(findKey(rows,RelayKey::Solo,3));assert(engine.voices[1]->mix.solo);
 for(unsigned i=0;i<64;i++){
  press(findKey(rows,RelayKey::Track,i%8));
  assert(engine.selected()==i%8&&rows==scroll.documentView);
 }
 std::sort(times.begin(),times.end());
 printf("PASS: 500 play/pause pairs, stable scroll and zoom, loop, mute, solo and 64 track selections. Handler pair p95 %.1f us\n",times[474]);
 engine.shutdown();
}}
