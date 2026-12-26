#include <chrono>
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
@interface CountingLane:ClipLane
@property unsigned paints;
@end
@implementation CountingLane
-(void)paintPage:(CGFloat)scale at:(double)tick{
 self.paints++;
 [super paintPage:scale at:tick];
}
@end

// Render into a wider backing store just as a row does. The leading and
// trailing three-bar cycles both cross the second eight-bar page.
static bool laneContained(){
 constexpr int pad=96,width=Layout::lane+2*pad,height=Layout::row;
 auto track=engine.project.tracks[0];
 NSDictionary *old=track[@"clip"];
 auto &voice=*engine.voices[0];
 SampleData fixture;
 BeatClock clock{rate,double(engine.transport.bpm())};
 fixture.pcm.resize(2*clock.frame(24*BeatClock::bar));
 fixture.waveform.build(fixture.pcm);
 std::swap(voice.sample,fixture);
 bool playing=voice.playing.exchange(true);
 auto pattern=@{@"id":@"phrase",@"name":@"Pattern",@"startTick":@0,@"bars":@3,@"enabled":@YES,
                @"durationTicks":@(9*BeatClock::bar),
                @"notes":@[@{@"key":@48,@"tick":@0,@"duration":@480,@"velocity":@96}]};
 NSMutableDictionary *next=[pattern mutableCopy];
 next[@"id"]=@"continuation";next[@"startTick"]=@(9*BeatClock::bar);next[@"durationTicks"]=@(15*BeatClock::bar);
 engine.updateTrack(0,@{@"clip":@{@"bars":@24,@"loop":@NO,@"enabled":@YES,@"placements":@[pattern,next]}});
 auto lane=[[CountingLane alloc]initWithFrame:NSMakeRect(0,0,Layout::lane,height)];
 lane.first=Timeline::span;
 std::vector<uint32_t> pixels(width*height);
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(pixels.data(),width,height,8,width*4,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);
 assert(ctx);
 CGContextTranslateCTM(ctx,pad,0);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 [lane drawRect:lane.bounds];
 auto expected=pixels;
 std::fill(pixels.begin(),pixels.end(),0);
 [lane drawRect:lane.bounds];
 assert(lane.paints==1&&pixels==expected);
 lane.first+=Timeline::span;
 [lane drawRect:lane.bounds];
 assert(lane.paints==2&&pixels!=expected);
 auto right=pixels;
 std::fill(pixels.begin(),pixels.end(),0);
 lane.first=1.5*Timeline::span;
 [lane drawRect:lane.bounds];
 assert(lane.paints==2);
 for(int y=0;y<height;y++){
  int start=y*width+pad,half=Layout::lane/2;
  for(int x=0;x<half;x++){
   assert(pixels[start+x]==expected[start+half+x]);
   assert(pixels[start+half+x]==right[start+x]);
  }
  assert(!pixels[start-1]&&!pixels[start+Layout::lane]);
 }
 // An exact half-pixel tie must not leave a transparent seam.
 std::fill(pixels.begin(),pixels.end(),0);
 lane.first=Timeline::span+Timeline::span*0.5/Layout::lane;
 [lane drawRect:lane.bounds];
 for(int x=0;x<Layout::lane;x++)assert(pixels[width*10+pad+x]);
 lane.first=2*Timeline::span;
 lane.quiet=YES;
 [lane drawRect:lane.bounds];
 assert(lane.paints==3);
 ++documentRevision;
 [lane drawRect:lane.bounds];
 assert(lane.paints==3); // An unrelated edit leaves the image valid.
 ++voice.laneRevision;
 [lane drawRect:lane.bounds];
 assert(lane.paints==4);
 voice.playing=false;
 [lane drawRect:lane.bounds];
 assert(lane.paints==5);
 voice.playing=playing;
 std::copy(expected.begin(),expected.end(),pixels.begin());
 [NSGraphicsContext restoreGraphicsState];
 CGContextRelease(ctx);
 voice.playing=playing;
 std::swap(voice.sample,fixture);
 engine.updateTrack(0,@{@"clip":old?:NSNull.null});
 // No empty rows around either strip, even where two partial clips meet.
 for(int y=0;y<height;y++){
  assert(pixels[width*y+pad+20]);
  assert(pixels[width*y+pad+Layout::lane-1]);
 }
 for(int y:{0,height/2-1,height-1}){
  auto row=pixels.data()+width*y+pad;
  int seam=int(round(Layout::lane/8.));
  // MIDI has a seam at the placement boundary. The source spans it.
  assert(row[20]==row[100]&&row[20]==row[370]);
  assert(row[seam-1]==row[20]&&row[seam+1]==row[20]);
  assert((row[seam]!=row[20])==(y<height/2));
 }
 for(int i=0;i<width*height;i++)
  if((i%width<pad||i%width>=width-pad)&&pixels[i])return false;
 return true;
}

static void testMeterBars(){
 constexpr int width=100,height=10;
 uint32_t pixels[height][width]={};
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(pixels,width,height,8,width*4,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);
 assert(ctx);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 RelayStyle::meter(NSMakeRect(0,0,width,height),.25,.75);
 [NSGraphicsContext restoreGraphicsState];
 CGContextRelease(ctx);
 auto lit=pixels[0][0],idle=pixels[0][width-1];
 assert(lit&&idle&&lit!=idle);
 for(int x=0;x<width;x++){
  assert(pixels[0][x]==(x<75?lit:idle));
  assert(pixels[4][x]==0&&pixels[5][x]==0);
  assert(pixels[9][x]==(x<25?lit:idle));
 }
 puts("PASS: continuous stereo meter fills and independent peak lengths");
}

static void checkLoopScheduling(){
 Clip clip;
 assert(clip.add(4,400,48,99));
 ClipPlayer player;
 assert(player.publish(clip));
 Transport transport;
 assert(transport.playLoop(100,4196)); // 25 frames/tick at 48 kHz, 120 BPM.
 struct Edge{unsigned velocity,offset;};
 std::vector<Edge> events;
 auto collect=[&](unsigned key,unsigned velocity,unsigned offset){
  assert(key==48);
  events.push_back({velocity,offset});
 };
 player.beginPlan(transport.plan(8192),48000,false,collect);
 player.until(4096,collect);
 assert(events.size()==1&&events[0].velocity==99&&events[0].offset==0);
 player.until(4097,collect); // drain through same-frame live input
 assert(events.size()==3&&!events[1].velocity&&events[2].velocity==99);
 assert(events[1].offset==4096&&events[2].offset==4096);
 player.until(8192,collect);
 assert(events.size()==3);
 player.beginPlan(transport.plan(256),48000,false,collect);
 player.until(256,collect);
 assert(events.size()==5&&!events[3].velocity&&events[4].velocity==99);
 assert(!events[3].offset&&!events[4].offset&&player.triggers==3);
 // Publishing while an AU buffer is being scheduled must affect only
 // the following callback. Exercise two interior wraps with live offsets.
 assert(transport.playFrom(4193));
 events.clear();
 player.beginPlan(transport.plan(8192),48000,false,collect);
 player.until(2,collect);
 assert(player.publish(Clip{}));
 player.until(4,collect);
 player.until(5000,collect);
 player.until(8192,collect);
 assert(events.size()==4&&events[0].offset==0&&!events[0].velocity);
 assert(events[1].offset==3&&events[1].velocity==99);
 assert(events[2].offset==4099&&!events[2].velocity);
 assert(events[3].offset==4099&&events[3].velocity==99);
 player.beginPlan(transport.plan(256),48000,false,collect);
 player.until(256,collect);
 assert(events.size()==5&&!events[4].velocity&&!events[4].offset);
 puts("PASS: channel-16 schedule releases before retriggers at interior and exact callback wraps");
}

static void checkOverdubMonitor(){
 Track a(97),b(98);
 Track *voices[]={&a,&b};
 for(auto *v:voices){
  v->sampler=std::make_unique<Sampler>();
  v->sample.pcm.resize(32768,1.f);
 }
 a.armed=true;
 auto old=input.selected.exchange(a.port.id);
 auto render=[&](unsigned start,TakeCapture *capture,unsigned end=0,unsigned frames=512){
  RenderBlock block{{{start,true,false,120},0,end,false},nullptr,frames,engine.scratch};
  block.capture=capture;
  block.prepare(voices,2);
  for(auto *v:voices)block.source(*v);
 };
 TakeCapture overdub;
 const unsigned loop=BeatClock{rate,120}.frame(240);
 assert(overdub.tape.begin(rate,120,0)&&overdub.tape.setLoop(0,240)&&overdub.prepareReplay(loop));
 input.receive(0x20903070,0,input.sourceToken(0));
 render(0,&overdub,loop);
 input.receive(0x20803000,0,input.sourceToken(0));
 for(unsigned start=512;start<loop;start+=512)render(start,&overdub,loop,std::min(512u,loop-start));
 assert(a.sampler->triggerCount==1&&!b.sampler->triggerCount);
 render(0,&overdub,loop);
 assert(a.sampler->triggerCount==2&&!b.sampler->triggerCount&&a.sampler->activeVoices==2);
 assert(overdub.pass==2&&overdub.strikes==1&&!overdub.replay.overloaded());
 render(512,nullptr,loop);
 assert(a.sampler->activeVoices==1&&!a.replay.owner);
 // Replace must stop a sounding sequencer note, suppress new ones on
 // armed tracks only, and resume normal scheduling on retirement.
 Clip clip;
 assert(clip.add(0,192,48,90)&&a.player.publish(clip)&&b.player.publish(clip));
 render(0,nullptr);
 assert(a.sampler->activeVoices==2&&b.sampler->activeVoices==1);
 TakeCapture replace;
 replace.replace=true;
 assert(replace.tape.begin(rate,120,0));
 render(512,&replace);
 assert(a.sampler->activeVoices==1&&b.sampler->activeVoices==1);
 TakeCapture another;
 another.replace=true;
 assert(another.tape.begin(rate,120,0));
 render(0,&another);
 assert(a.player.triggers==1&&b.player.triggers==2);
 render(0,nullptr);
 assert(a.player.triggers==2&&b.player.triggers==3);
 input.selected=old;
 puts("PASS: overdub replay on armed tracks, separate gates, retirement, replace and resume");
}
static void checkTakeClock(){
 TakeCapture capture;
 assert(capture.tape.begin(rate,120,0));
 const BeatClock clock{rate,120};
 auto start=clock.frame(BeatClock::bar);
 auto span=unsigned(clock.frame(240));
 assert(!capture.block({{start,false,false,120},0,0,false},span).owner);
 auto first=capture.block({{start,true,true,120},0,0,false},span);
 first.event(4,144,60,97,span/2);
 capture.report();assert(capture.strikes==1);
 auto second=capture.block({{start+span,true,false,120},0,0,false},span);
 second.disconnect(4);
 second.event(4,144,62,64,0);
 assert(capture.tape.finish(capture.endFrame));
 assert(capture.tape.count()==2&&capture.tape.startTick()==BeatClock::bar);
 auto notes=capture.tape.notes();
 assert(notes[0].tick==120&&notes[0].duration==120&&notes[0].velocity==97);
 assert(notes[1].tick==240&&notes[1].duration==240);
 puts("PASS: recorder origin, timestamp offset, disconnect and held note at stop");
}
static void checkLoopAudio(){
 auto &a=*engine.voices[0],&b=*engine.voices[1];
 a.regions.active=true;
 a.regions.spans={{100,103,0,3,nullptr},{4194,4196,3,2,nullptr}};
 a.sample.pcm[0]=.5;a.sample.pcm[6]=1;
 b.playing=true;
 auto original=b.sample.pcm;
 b.sample.pcm.resize(2*112);
 for(unsigned i=0;i<b.length();++i)b.sample.pcm[2*i+1]=float(i)/128;
 float l[8192],r[8192];
 struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
 assert(engine.transport.setLoop(100,4196));
 assert(engine.transport.playFrom(4194));
 assert(!mixTracks(nullptr,nullptr,8192,(AudioBufferList*)&buf));
 for(unsigned i=0;i<8192;++i){
  unsigned frame=100+(4094+i)%4096;
  assert(l[i]==(frame==4194?.6f:frame==100?.3f:0.f));
  assert(r[i]==(frame<b.length()?.6f*float(frame)/128:0));
 }
 assert(engine.transport.position()==4194);
 assert(engine.masterPeak==.6f&&a.mix.peak==.6f);
 assert(engine.masterMeters[0].drain()==.6f&&engine.masterMeters[1].drain()>0);
 assert(!mixTracks(nullptr,nullptr,2,(AudioBufferList*)&buf));
 assert(b.position==2*100);
 b.sample.pcm=std::move(original);
 assert(engine.transport.seek(4194));
 // A live hit spanning the wrap must play through to its natural end.
 input.receive(0x2090307f,0,0);
 assert(!mixTracks(nullptr,nullptr,4,(AudioBufferList*)&buf));
 assert(b.sampler->activeVoices==1&&b.sampler->cursor==4&&input.held==1);
 input.receive(0x20803000,0,0);
 Clip sequence;
 assert(sequence.add(4,200,48,100));
 assert(b.player.publish(sequence));
 auto old=b.sampler->triggerCount.load();
 assert(engine.transport.playFrom(4194));
 assert(!mixTracks(nullptr,nullptr,8192,(AudioBufferList*)&buf));
 assert(b.sampler->triggerCount==old+2);
 assert(b.player.publish(Clip{}));
 engine.transport.clearLoop();engine.transport.stop();
 assert(!mixTracks(nullptr,nullptr,32,(AudioBufferList*)&buf));
 assert(!input.held);
 a.regions={};
 a.sample.pcm[0]=a.sample.pcm[6]=0;
 for(unsigned i=0;i<b.length();++i)b.sample.pcm[2*i+1]=0;
 b.playing=false;
 for(auto &m:engine.masterMeters)m.drain();
 puts("PASS: transport wrap and finite source padding, peaks, live keyboard continuity");
}

// Exercise the real C++ / Rust boundary with deterministic stereo processors.
static void testInsertOrder(){
 Track track(1);
 track.sampler=std::make_unique<Sampler>();
 for(unsigned i=0;i<blockLimit;++i)track.sample.pcm.insert(track.sample.pcm.end(),{.125f,-.25f});
 track.playing=true;
 AudioTimeStamp ts{};
 ts.mSampleTime=23;
 RenderBlock block{{{0,true,false,120}},&ts,0,engine.scratch};
 auto read=[&](unsigned n){
  block.n=n;
  track.player.beginPlan(block.plan,rate,false,RenderBlock::sender(track));
  return block.source(track);
 };
 struct Processor{
  float gain,offset;
  static bool process(void *ctx,const AudioTimeStamp *time,unsigned n,
                      const float *l,const float *r,float *a,float *b,bool){
   auto &p=*static_cast<Processor*>(ctx);
   assert(time->mSampleTime==23&&l!=a&&r!=b);
   for(unsigned i=0;i<n;++i){
    a[i]=p.gain*l[i]+p.offset;
    b[i]=p.gain*r[i]+p.offset;
   }
   return p.gain!=0;
  }
 };
 Processor gain{2,0},offset{1,.25f},failed{0,99};
 EffectBinding g{&gain,Processor::process,false,0},o{&offset,Processor::process,false,0},f{&failed,Processor::process,false,0};
 auto install=[&](std::vector<EffectBinding> order){
  EffectChain next;
  assert(next.prepare(order));
  track.chain.swap(next);
 };
 install({o,g});
 auto x=read(blockLimit);assert(x.left[blockLimit-1]==.75f&&x.right[0]==0);
 install({g,f,o});
 x=read(7);assert(x.left[0]==.5f&&x.right[6]==-.25f&&track.chain.errors()==1);
 g.bypass=true;install({g});
 x=read(32);assert(x.left[31]==.1875f&&x.right[31]==-.375f);
 install({g}); // Republish while ramping. A new ramp would not yet be dry.
 x=read(33);assert(x.left[30]>.125f&&x.left[31]==.125f&&x.left[32]==.125f);
 float tail=0;
 auto delay=[](void *ctx,const AudioTimeStamp *,unsigned n,
               const float *l,const float *r,float *a,float *b,bool panic){
  auto &memory=*static_cast<float*>(ctx);
  if(panic)memory=0;
  for(unsigned i=0;i<n;++i){a[i]=memory;memory=l[i];b[i]=r[i];}
  return true;
 };
 install({{&tail,delay,false,0}});
 x=read(1);assert(x.left[0]==0&&x.right[0]==-.25f);
 track.playing=false;
 x=read(2);assert(x.left[0]==.125f&&x.left[1]==0&&x.right[0]==0);
 tail=1;block.panic=true;
 x=read(1);assert(tail==0&&x.left[0]==0);
 install({});assert(!read(1).left);
 EffectChain invalid;
 assert(!invalid.prepare(std::vector<EffectBinding>(33,g)));
 assert(!invalid.prepare({{nullptr,nullptr,false,0}}));
 puts("PASS: ordered stereo inserts, bypass ramp, failed stage, silent tail, panic and empty fast path");
}

static NSDictionary *mixLane(NSString *kind,double start,double end,unsigned tick=1){
 return @{@"target":@{@"kind":kind},@"points":@[
  @{@"tick":@0,@"value":@(start),@"shape":@"hold"},
  @{@"tick":@(tick),@"value":@(end),@"shape":@"hold"}]};
}

static void testMixAutomation(){
 TrackGraph graph;
 auto source=std::make_unique<Track>(1);
 source->sampler=std::make_unique<Sampler>();
 source->sample.pcm.assign(2*51,.5f);
 source->playing=true;
 source->mix.mute=true;
 graph.append(std::move(source));
 RoutePlan plan;
 assert(plan.prepare(routeNodes(graph),{},true));
 NSDictionary *gain=mixLane(@"gain",.5,1);
 plan.automate(0,gain,0);
 plan.automate(0,mixLane(@"pan",-1,1),0);
 plan.automate(0,mixLane(@"mute",0,1,2),0);
 assert(!plan.automationValue(0,gain[@"target"]));
 // Frame 25 is tick one. Frame 50 mutes, then the window wraps at 51.
 RenderBlock block{{{24,true,false,120},0,51},nullptr,28,engine.scratch};
 float l[28],r[28];
 graph.render(block,plan,28,l,r);
 assert(l[0]==.25f&&r[0]==0);
 for(int i=1;i<=25;i++)assert(l[i]==0&&r[i]==.5f);
 assert(l[26]==0&&r[26]==0&&l[27]==.25f&&r[27]==0);
 assert([plan.automationValue(0,gain[@"target"]) isEqual:@.5]);
 assert(graph[0]->mix.mute.load());
 puts("PASS: gain, pan, mute, wrap, atomic readback and unchanged manual state");
}

static void testReturnGraph(){
 TrackGraph graph;
 // A return before its source in visual order. Its one-frame, inverted
 // output must cancel the aligned dry tap across callback boundaries.
 auto bus=std::make_unique<Track>(11);
 bus->isReturn=true;
 bus->mix.gain=1;
 float memory=0;
 auto invert=[](void *context,const AudioTimeStamp*,unsigned n,const float *l,const float *r,float *a,float *b,bool panic){
  auto &last=*static_cast<float*>(context);
  if(panic)last=0;
  for(unsigned i=0;i<n;++i){a[i]=-last;last=l[i];b[i]=0;assert(r[i]==0);}
  return true;
 };
 assert(bus->chain.prepare({{&memory,invert,false,1}}));
 assert(bus->chain.latency()==1);
 graph.append(std::move(bus));
 auto send=std::make_unique<Track>(12);
 send->sampler=std::make_unique<Sampler>();
 send->sample.pcm={.5f,.125f};
 send->playing=true;
 send->mix.gain=.5f;send->mix.pan=-1;
 graph.append(std::move(send));
 RoutePlan plan;
 assert(plan.prepare(routeNodes(graph),{{1,0,1}})&&plan.latency()==1);
 RenderBlock block{{{0,true,false,120}},nullptr,1,engine.scratch};
 auto frame=[&]{
  float l,r;
  graph.render(block,plan,1,&l,&r);
  assert(r==0);
  return l;
 };
 assert(frame()==0&&frame()==0);
 graph[1]->mix.solo=true;
 assert(frame()==0);
 graph[1]->mix.solo=false;graph[0]->mix.solo=true;
 assert(frame()==-.25f);
 graph[0]->mix.solo=false;
 graph[1]->playing=false;
 assert(frame()==0&&frame()==0);
 // Impulse at frame 24. Its delayed dry and wet taps must retain the
 // original gain across the block boundary and the breakpoint at tick 1.
 RoutePlan automated;
 assert(automated.prepare(routeNodes(graph),{{1,0,0}}));
 automated.automate(1,mixLane(@"send",.5,0),0);
 automated.automate(1,mixLane(@"gain",1,0),0);
 automated.automate(0,mixLane(@"gain",.5,0),0);
 plan.swap(automated);
 graph[1]->sample.pcm.assign(2*27,0);
 graph[1]->sample.pcm[2*24]=.5f;
 graph[1]->playing=true;
 block.plan.block.start=24;
 assert(frame()==0);
 block.plan.block.start=25;
 assert(frame()==.375f);
 block.plan.block.start=26;
 assert(frame()==0);
 graph[1]->playing=false;
 // Extend the active graph to thirty sources feeding two returns. Exercise
 // delay taps across both direct and cascaded sends without a device.
 auto last=std::make_unique<Track>(13);
 last->isReturn=true;
 graph.append(std::move(last));
 std::vector<RouteSend> sends{{0,2,.5f}};
 graph[0]->mix.solo=false;
 for(unsigned i=3;i<32;i++){
  auto track=std::make_unique<Track>(11+i);
  track->sampler=std::make_unique<Sampler>();
  track->sample.pcm.resize(2*512);
  for(unsigned i=0;i<512;++i)track->sample.pcm[2*i]=.125f;
  track->playing=true;
  graph.append(std::move(track));
 }
 for(unsigned i=1;i<32;i++)if(i!=2){
  sends.push_back({i,0,.125f});
  sends.push_back({i,2,.125f});
 }
 RoutePlan dense;
 assert(dense.prepare(routeNodes(graph),sends));
 auto benchmark=[&](const char *label){
  for(unsigned n:{64u,128u,256u}){
   float l[256],r[256];
   block.n=n;
   std::array<double,500> times;
   for(auto &elapsed:times){
    auto start=std::chrono::steady_clock::now();
    graph.render(block,dense,n,l,r);
    elapsed=std::chrono::duration<double,std::micro>(std::chrono::steady_clock::now()-start).count();
    assert(std::isfinite(l[n-1])&&r[n-1]==0);
   }
   std::sort(times.begin(),times.end());
   double budget=n*1e6/48000;
   printf("%s32 tracks, 61 sends, %u frames: p99 %.1f us, max %.1f us, budget %.1f us, misses %td\n",
          label,n,times[495],times.back(),budget,times.end()-std::upper_bound(times.begin(),times.end(),budget));
  }
 };
 benchmark("");
 for(unsigned i=0;i<32;i++){
  dense.automate(i,mixLane(@"gain",.5,.75),0);
  dense.automate(i,mixLane(@"pan",-1,-.5),0);
 }
 for(auto edge:sends)dense.automate(edge.from,mixLane(@"send",.125,.25),edge.to);
 benchmark("125 mix lanes, ");
 puts("PASS: delayed return cancellation, topological render, post-pan and solo feeder paths");
}

#include "../Sources/Relay/AudioPass.h"
static void audioMonitorTest(){
 auto row=[RelayProject newTrack:audioLaneSource kind:@"sample"];
 auto lane=engine.prepareTrack(row);
 assert(lane->audioLane&&!lane->length()&&lane->route.external());
 static float scratch[4][blockLimit];
 float l[]={.2f,.5f},r[]={.1f,.6f};
 RenderBlock block{{},nullptr,2,scratch};
 block.inputPair={l,r};
 auto signal=block.source(*lane);
 assert(!signal.left);
 lane->armed=true;
 signal=block.source(*lane);
 assert(signal.left[1]==l[1]&&signal.right[0]==r[0]);
 lane->route={AudioFeed::Right,Listen::In};
 lane->armed=false;
 signal=block.source(*lane);
 assert(signal.left[1]==r[1]&&signal.right[0]==r[0]);
 lane->route={AudioFeed::Master,Listen::Off};
 lane->armed=true;
 block.recordingAudio=true;
 signal=block.source(*lane);
 assert(signal.left[1]==0&&signal.right[0]==0);
 puts("PASS: region-only audio track, Auto/In monitoring, mono routing and resampling isolation");
}
static void audioPassTest(){
 NSString *base=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 NSString *raw=[base stringByAppendingString:@".wav"],*mix=[base stringByAppendingString:@"-mix.wav"];
 AudioPass pass;
 assert(pass.startStream(AudioFeed::Left,raw.fileSystemRepresentation,48000));
 assert(pass.startStream(AudioFeed::Master,mix.fileSystemRepresentation,48000));
 Transport::Plan plan{};plan.block.running=true;plan.block.start=512;
 float l[8]={0,0,0,1},r[8]={0,0,.5};
 pass.render(plan,8,{l,r},3,{l,r});
 assert(!pass.failed&&pass.length==8&&pass.start==512);
 pass.stopping=true;
 plan.block.running=false;
 pass.render(plan,8,{l,r},3,{l,r});
 assert(pass.drained&&pass.finish());
 auto a=decodeSample(raw,48000),b=decodeSample(mix,48000);
 assert(a.pcm.size()==16&&b.pcm.size()==16);
 assert(a.pcm[0]==1&&a.pcm[1]==1&&b.pcm[5]==.5&&b.pcm[6]==1);
 for(NSString *path in @[raw,mix])assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
 AudioPass missing;
 assert(missing.startStream(AudioFeed::Stereo,raw.fileSystemRepresentation,48000));
 plan.block.running=true;
 missing.render(plan,8,{},0,{l,r});
 assert(missing.failed);
 missing.cancel();
 assert(![NSFileManager.defaultManager fileExistsAtPath:raw]);
 puts("PASS: audio capture, impulse latency alignment, master resample, input loss and cancellation");
}
int main(int argc,char **argv){@autoreleasepool{
 audioPassTest();audioMonitorTest();
 testInsertOrder();
 testMixAutomation();
 testReturnGraph();
 testMeterBars();
 for(double gain:{0.,.01,.355,.71,1.})
  assert(fabs(mixerValue(false,faderPosition(false,gain))-gain)<1e-9);
 for(double pan:{-1.,-.32,0.,.24,1.})
  assert(fabs(mixerValue(true,faderPosition(true,pan))-pan)<1e-9);
 puts("PASS: gain, silence and signed pan fader conversions");
 for(int i=0;i<3;i++){
  int step=Roll::grid(i);
  for(int t=0;t<Roll::bar;t+=step)
   assert(Roll::column(Roll::pixel(t))==t);
 }
 assert(Roll::fit(@[],48)==48);
 int bassLow=Roll::fit(@[@{@"key":@28},@{@"key":@38}],48);
 assert(bassLow<=28&&bassLow+Roll::rows>38);
 assert(Roll::fit(@[@{@"key":@127}],48)==112);
 assert(Roll::row(Roll::y)==15&&Roll::row(Roll::y+16*Roll::h-1)==0);
 puts("PASS: piano roll grid hit testing and pitch rows");
 SampleData tiny;
 tiny.pcm={1,-1,2,-2,3,-3};
 float l[11],r[11];
 assert(relay_source(tiny.pcm.data(),3,1,l,r,11)==3);
 for(unsigned i=0;i<11;i++)assert(l[i]==(i<2?2+i:0)&&r[i]==-l[i]);
 puts("PASS: short stereo source ends within one callback");
 RenderStats stats;
 stats.record(0,0,48000,true);
 stats.record(1000000,48,48000,false);
 stats.record(2000000,48,48000,false);
 stats.record(22000000,11904,48000,false);
 assert(stats.overruns==1&&stats.failures==1&&stats.peakPermille==2000);
 assert(stats.loadPermille==100&&stats.blockSize==11904);
 puts("PASS: weighted render load, failed callbacks and strict overrun threshold");
 Transport visual;
 visual.play();visual.advance(512,1000);
 assert(visual.displayFrame(900,.5)==0&&visual.displayFrame(1257,.5)==128.5);
 visual.advance(512,2024);
 assert(visual.displayFrame(2000,.5)==500&&visual.displayFrame(5024,.5)==1024);
 visual.pause();visual.advance(512,3048);assert(visual.displayFrame(3100,.5)==1024);
 assert(visual.displayFrame(2500,.5)==750);
 visual.advance(512,4072);assert(visual.displayFrame(2800,.5)==900);
 visual.play();visual.advance(512,5096);
 assert(visual.displayFrame(4796,.5)==1024&&visual.displayFrame(5196,.5)==1074);
 visual.stop();visual.advance(512,4072);assert(visual.displayFrame(4100,.5)==0);
 visual.play();visual.advance(64);assert(visual.displayFrame(9000,.5)==64);
 puts("PASS: display interpolation, output stall, pause, rewind and missing host timestamps");
 // Force each boundary between a command and the callback that observes it.
 using Mode=Transport::Mode;
 Transport transition;
 transition.pause();assert(transition.mode()==Mode::Stopped);
 transition.play();transition.pause();assert(transition.mode()==Mode::Paused&&transition.position()==0);
 transition.play();transition.advance(512,1000);
 transition.stop();
 assert(transition.mode()==Mode::Stopped&&transition.position()==0&&transition.displayFrame(1500,1)==0);
 transition.pause();assert(transition.mode()==Mode::Stopped);
 transition.play();assert(transition.mode()==Mode::Playing&&transition.position()==0);
 assert(transition.advance(256,2000).rewind&&transition.position()==256);
 transition.pause();transition.pause();assert(transition.mode()==Mode::Paused&&transition.position()==256);
 assert(transition.setTempo(120)&&transition.mode()==Mode::Paused);
 assert(transition.setTempo(135)&&transition.mode()==Mode::Stopped&&transition.position()==0);
 assert(transition.advance(128).rewind);
 transition.stop();assert(transition.advance(128).rewind);
 puts("PASS: explicit modes before and after callback acknowledgment");
 Transport clock;
 assert(!clock.advance(64).running);
 clock.play();assert(clock.advance(17).start==0&&clock.position()==17);
 clock.pause();assert(clock.advance(512).start==17&&clock.position()==17);
 clock.play();assert(clock.advance(3).start==17);
 clock.stop();clock.play();auto restarted=clock.advance(2);
 assert(restarted.start==0&&restarted.rewind&&clock.position()==2);
 puts("PASS: transport play, pause, resume and stop/play between callbacks");
 assert(!clock.setTempo(0)&&!clock.setTempo(301)&&!clock.setTempo(65536+137)&&clock.running());
 assert(clock.setTempo(137)&&!clock.running());
 clock.play();auto change=clock.advance(17);
 assert(change.rewind&&change.start==0&&change.bpm==137);
 for(double sr:{44100.,48000.,96000.}){
  BeatClock c{sr,137};
  for(uint64_t t:{0ull,960ull,3840ull,384000000ull}){
   auto f=c.frame(t);assert(c.lower(f)==t&&c.lower(f+1)==t+1);
   auto pos=c.position(f);assert(pos.bar==1+t/3840&&pos.beat==1+t%3840/960&&pos.tick==0);
   assert(c.frame(t)==uint64_t(llround(t*sr*60/(137*960))));
  }
 }
 assert(BeatClock::snap(119,240)==0&&BeatClock::snap(120,240)==240);
 puts("PASS: tempo epochs, quantization and absolute tick boundaries");
 DesktopStats displayStats;
 displayStats.launch(1);
 displayStats.display(1.01,true);
 displayStats.display(1.02,false);
 displayStats.display(5,true);
 assert(displayStats.gaps==0);
 displayStats.refreshed({1,2,3,4,5},5.01);
 displayStats.display(5.02,true);
 assert(fabs(displayStats.firstDisplay-10)<.001);
 for(int i=0;i<10;i++)displayStats.display(5.1+i*.1,true);
 assert(displayStats.gaps==10&&displayStats.recent.count==8&&fabs(displayStats.lastGap-100)<.001);
 assert([displayStats.recent.lastObject[@"lastEvent"] isEqual:@"refresh"]);
 assert([displayStats.timings()[@"install"] intValue]==4);
 puts("PASS: display diagnostics ignore hidden intervals and keep eight recent gaps");
 // Simulated timestamps make gap attribution independent of CI scheduling.
 DesktopStats presentation;
 presentation.display(1,true);
 presentation.refreshed({0,0,0,1,11},1.012,100);
 presentation.runLoop(kCFRunLoopAfterWaiting,1.013); // unmatched wake
 presentation.runLoop(kCFRunLoopBeforeWaiting,1.022);
 presentation.runLoop(kCFRunLoopAfterWaiting,1.032);
 presentation.runLoop(kCFRunLoopBeforeWaiting,1.034);
 presentation.runLoop(kCFRunLoopAfterWaiting,1.065);
 presentation.display(1.066,true,111);
 NSDictionary *snapshot=presentation.recent.lastObject[@"loadMs"];
 auto expectMs=[](NSDictionary *timings,NSString *key,double expected){
  assert(timings[key]&&fabs([timings[key] doubleValue]-expected)<.001);
 };
 expectMs(snapshot,@"refreshToDisplay",54);
 expectMs(snapshot,@"refreshToFirstWait",10);
 expectMs(snapshot,@"refreshToDisplayRunLoopWait",41);
 expectMs(snapshot,@"refreshToDisplayMainCPU",11);
 assert(!presentation.awaitingDisplay());
 presentation.display(1.126,true);
 assert(!presentation.recent.lastObject[@"loadMs"]);
 presentation.refreshed({},1.13,200);
 presentation.runLoop(kCFRunLoopBeforeWaiting,1.131);
 presentation.refreshed({},1.132,201); // supersede the incomplete wait
 presentation.runLoop(kCFRunLoopAfterWaiting,1.134);
 presentation.display(1.14,true,208);
 expectMs(presentation.timings(),@"refreshToDisplayRunLoopWait",0);
 expectMs(presentation.timings(),@"refreshToFirstWait",0);
 expectMs(presentation.timings(),@"refreshToDisplayMainCPU",7);
 expectMs(snapshot,@"refreshToDisplayMainCPU",11);
 assert([NSJSONSerialization isValidJSONObject:presentation.recent]);
 puts("PASS: post-refresh CPU, run-loop waits and per-gap snapshots");
 DesktopStats stages;
 stages.launch(1);
 stages.display(1,true);
 stages.record(DesktopStats::Initialize,1.001,1.063);
 stages.record(DesktopStats::Refresh,1.063,1.070);
 stages.record(DesktopStats::LanePaint,1.071,1.074);
 stages.record(DesktopStats::LanePaint,1.075,1.077);
 stages.display(1.08,true);
 NSDictionary *stageMs=stages.recent.lastObject[@"stageMs"];
 assert(fabs([stageMs[@"auInitialize"] doubleValue]-62)<.001);
 assert(fabs([stageMs[@"lanePaint"] doubleValue]-5)<.001);
 assert(fabs([stages.timings()[@"refreshToFirstLanePaint"] doubleValue]-4)<.001);
 NSDictionary *paint=stages.stageStats()[@"lanePaint"];
 assert([paint[@"count"] intValue]==2&&fabs([paint[@"maxMs"] doubleValue]-3)<.001);
 stages.record(DesktopStats::Snapshot,1.08,1.085);
 stages.display(1.09,true);
 stages.display(1.16,true);
 assert([stages.recent.lastObject[@"stageMs"] count]==0);
 stages.record(DesktopStats::Refresh,1.16,1.18);
 assert([stages.timings()[@"refreshToFirstLanePaint"] doubleValue]==0);
 assert([NSJSONSerialization isValidJSONObject:stages.stageStats()]);
 puts("PASS: completed UI stages, first lane paint and gap isolation");
 desktop=true;engine.project=[RelayProject new];NSString *path=@(argv[1]);
 engine.addTrack(path,@"sample");engine.addTrack(path,@"sample");
 assert(engine.voices.size()==2&&engine.voices[0]->sample.pcm.size()>0);
 if(!laneContained()){fprintf(stderr,"Clip painted over track controls\n");return 1;}
 NSDictionary *diagnostics=desktopCommand(@{@"op":@"status"});
 assert([diagnostics[@"uiStages"][@"lanePaint"][@"count"] unsignedIntValue]==9);
 puts("PASS: continuous clip fills, repeat seams and bounded partial cycles");
 auto stereo=stereoPath(engine.current()->sample,{0,engine.current()->length()},NSMakeRect(0,0,200,80),2);
 assert(stereo->samples.front().y==20&&stereo->samples.back().y==60);
 auto coarse=stereoPath(engine.current()->sample,{0,engine.current()->length()},NSMakeRect(0,0,4,80),2);
 assert(coarse->columns.size()==16&&NSMidY(coarse->columns[1])-NSMidY(coarse->columns[0])==40);
 auto partial=stereoPath(engine.current()->sample,{1,7},NSMakeRect(20,10,40,48),2);
 assert(partial->samples.front().x==20&&partial->samples.back().x==60);
 assert(partial->samples.front().y==22&&partial->samples.back().y==46);
 checkTakeClock();checkOverdubMonitor();checkLoopScheduling();checkLoopAudio();
 engine.transport.play();engine.setMix(0,@{@"loopEnabled":@YES});engine.setMix(1,@{@"loopEnabled":@YES});
 engine.voices[0]->sample.pcm[0]=.25;engine.voices[1]->sample.pcm[0]=.5;
 float left[256],right[256];
 struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
 {
  RenderAccess::Claim handoff(renderAccess);
  assert(handoff);
  auto frame=engine.transport.position();
  std::fill_n(left,256,1.f);std::fill_n(right,256,1.f);
  AudioUnitRenderActionFlags flags=0;
  assert(!render(nullptr,&flags,nullptr,0,64,(AudioBufferList*)&buf));
  assert(flags&kAudioUnitRenderAction_OutputIsSilence);
  for(unsigned i=0;i<256;i++)assert(left[i]==(i<64?0:1)&&right[i]==left[i]);
  assert(engine.transport.position()==frame);
 }
 puts("PASS: callback returns bounded silence during exclusive project handoff");
 assert(!mixTracks(nullptr,nullptr,256,(AudioBufferList*)&buf));
 assert(fabs(left[0]-.45)<.0001&&right[0]==0);
 assert(engine.masterPeak.load()==left[0]);
 assert(engine.masterMeters[0].drain()==left[0]&&engine.masterMeters[1].drain()==0);
 assert(engine.masterMeters[0].drain()==0);
 // Once the source ends, preview and MIDI still work independently.
 auto &loop=*engine.voices[0];
 loop.sampler->preview(0);
 assert(!mixTracks(nullptr,nullptr,32,(AudioBufferList*)&buf));
 assert(loop.sampler->triggerCount==1&&loop.sampler->idle()&&left[0]>0);
 assert(!mixTracks(nullptr,nullptr,32,(AudioBufferList*)&buf)&&left[0]==0);
 engine.transport.pause();assert(!mixTracks(nullptr,nullptr,31,(AudioBufferList*)&buf));
 assert(left[0]==0&&engine.transport.position()==320);
 engine.transport.stop();assert(!mixTracks(nullptr,nullptr,21,(AudioBufferList*)&buf));
 assert(engine.transport.position()==0);
 SliceMap cuts;cuts.root=60;assert(cuts.divide(4));
 assert(engine.setSampler(1,&cuts,nil));engine.setMix(1,@{@"loopEnabled":@NO});
 engine.current()->sample.pcm[2*8]=.75f;
 input.receive(0x20903d7f,0,0);
 input.receive(0x20803d00,0,0);
 assert(!mixTracks(nullptr,nullptr,32,(AudioBufferList*)&buf));
 assert(engine.current()->sampler->lastSlice==1&&left[0]>0&&left[8]==0);
 assert(engine.transport.position()==0&&input.held==0);
 assert(engine.setSampler(1,nullptr,@YES));
 assert(!engine.voices[0]->sampler->choke);
 engine.transport.play();
 input.receive(0x20903c7f,0,0);
 input.receive(0x20903d7f,0,0);
 assert(!mixTracks(nullptr,nullptr,2,(AudioBufferList*)&buf));
 assert(engine.current()->sampler->activeVoices==1&&engine.current()->sampler->activeMask==2);
 assert(engine.voices[0]->position==4&&engine.voices[0]->mix.peak>0);
 NSMutableDictionary *doc=[emptyClip() mutableCopy];
 doc[@"notes"]=@[@{@"key":@60,@"tick":@0,@"duration":@1,@"velocity":@1}];
 NSMutableDictionary *old=[engine.project.document mutableCopy];old[@"version"]=@1;
 [old removeObjectForKey:@"bpm"];assert([RelayProject read:old].bpm==120);
 engine.setBpm(134);engine.setClip(1,[doc copy]);engine.transport.play();
 auto before=engine.current()->sampler->triggerCount.load();
 assert(!mixTracks(nullptr,nullptr,64,(AudioBufferList*)&buf));
 assert(engine.current()->sampler->triggerCount==before+1&&!engine.current()->sampler->activeVoices);
 NSString *dest=[path stringByAppendingString:@".relayproject"];
 engine.saveProject(dest);NSString *key=engine.project.selected;
 engine.replaceProject([RelayProject new]);assert(!engine.voices.size());
 engine.replaceProject([RelayProject read:[NSDictionary dictionaryWithContentsOfFile:dest]]);
 assert(engine.voices.size()==2&&[engine.project.selected isEqual:key]&&engine.voices[0]->playing&&!engine.transport.running());
 assert(engine.transport.bpm()==134&&[engine.project.tracks[1][@"clip"] isEqual:doc]);
 doc[@"bars"]=@1.5;
 @try{engine.setClip(1,doc);assert(false);}@catch(NSException *e){}
 assert([engine.project.tracks[1][@"clip"][@"bars"] intValue]==1);
 assert(engine.current()->slices.root==60&&engine.current()->slices.count==4);
 assert(engine.current()->slices.edge[1]==.25&&!engine.current()->playing);
 assert(engine.current()->sampler->choke&&!engine.voices[0]->sampler->choke);
 NSDictionary *state=desktopCommand(@{@"op":@"clip",@"track":key});
 NSDictionary *request=@{@"op":@"clip-double",@"track":key,@"revision":state[@"revision"]};
 NSDictionary *doubled=desktopCommand(request);
 assert([doubled[@"clip"][@"notes"] count]==2&&[doubled[@"clip"][@"notes"][1][@"tick"] intValue]==3840);
 assert(desktopCommand(request)[@"error"]);
 engine.project.selected=engine.project.tracks[0][@"id"];engine.focusTrack();
 NSDictionary *updated=desktopCommand(@{@"op":@"clip-set",@"track":key,@"revision":doubled[@"revision"],@"clip":emptyClip()});
 assert([updated[@"clip"][@"notes"] count]==0&&engine.selected()==0&&!engine.project.tracks[0][@"clip"]);
 engine.project.selected=key;engine.focusTrack();
 assert([desktopCommand(@{@"op":@"play"})[@"running"] boolValue]);
 assert(![desktopCommand(@{@"op":@"pause"})[@"running"] boolValue]);
 assert([desktopCommand(@{@"op":@"tempo",@"bpm":@150})[@"bpm"] intValue]==150);
 desktopCommand(@{@"op":@"stop"});
 puts("PASS: agent clip read, duplicate, stale rejection, targeted replacement and transport");
 puts("PASS: sampler choke leaves separate loop playing and recalls per track");
 puts("PASS: sampler keyboard routing while stopped and chop project recall");
 @try{engine.addTrack(@"/missing.wav",@"sample");assert(false);}@catch(NSException *e){assert(engine.voices.size()==2);}
 {
  auto original=engine.current();
  auto badTempo=[RelayProject new];
  @try{badTempo.bpm=0;assert(false);}@catch(NSException *e){}
  assert(badTempo.bpm==120);
  assert(engine.current()==original&&engine.voices.size()==2);
  RenderAccess::Claim callback(renderAccess);
  assert(callback&&!output);
  @try{engine.removeTrack(0);assert(false);}@catch(NSException *e){}
  @try{engine.replaceProject([RelayProject new]);assert(false);}@catch(NSException *e){}
  assert(engine.current()==original&&engine.voices.size()==2&&engine.project.tracks.count==2);
 }
 puts("PASS: failed graph publication preserves active tracks and selection");
 engine.removeTrack(0);
 assert(engine.voices.size()==1&&engine.current()==engine.voices[0]);
 assert([engine.project.selected isEqual:key]);
 auto invalid=[RelayProject new];[invalid add:@"/missing.wav" kind:@"sample"];
 @try{engine.replaceProject(invalid);assert(false);}@catch(NSException *e){assert(engine.voices.size()==1&&[engine.project.selected isEqual:key]);}
 puts("PASS: sample decode, simultaneous mix, save, reopen, missing source");
 // A solo must not push the other tracks back onto the main-thread painter.
 auto preview=[RelayProject new];
 [preview add:path kind:@"sample"];[preview add:path kind:@"sample"];
 assert([preview update:0 values:@{@"loopEnabled":@YES}]);
 assert(([preview update:1 values:@{@"solo":@YES,@"loopEnabled":@NO}]));
 TrackGraph staged;
 engine.stageProject(staged,preview,nullptr,rate);
 assert(anySolo(staged)&&quietLane(*staged[0],true)&&!quietLane(*staged[1],true));
 auto pages=initialPages(preview,staged,rate,2);
 assert(pages.count==2);
 for(id image in pages.allValues)assert(CGImageGetWidth((__bridge CGImageRef)image)==2*Layout::lane);
 puts("PASS: first pages cover quiet loops and soloed source previews at display scale");
 auto next=[RelayProject read:[NSDictionary dictionaryWithContentsOfFile:dest]];
 uint64_t revision=documentRevision;
 __block bool loaded=false;
 @try{PreparedProject{}.read(path,rate);assert(false);}@catch(NSException *e){assert(engine.voices.size()==1);}
 const double sampleRate=rate;
 loadMedia<PreparedProject>(@"Loading",^(PreparedProject &media){
  assert(!NSThread.isMainThread);
  media.read(dest,sampleRate);
  auto pcm=media.samples[0].pcm.data();
  engine.stageProject(media.staged,media.project,&media.samples,sampleRate);
  assert(media.staged[0]->sample.pcm.data()==pcm);
  uiStats.record(DesktopStats::Instantiate,1,1.1);
 },^(PreparedProject &media){
  auto prepared=media.project;
  auto &batch=media.samples;
  assert(prepared!=next&&[prepared.document isEqual:next.document]);
  assert([NSThread isMainThread]&&batch.size()==2);
  assert([workerStages[@"auInstantiate"][@"count"] intValue]==1);
  auto pcm=media.staged[0]->sample.pcm.data();
  @try{installProject(media,revision);assert(false);}
  @catch(NSException *e){assert(engine.voices.size()==1&&engine.project!=next);}
  installProject(media,documentRevision);
  assert(engine.voices[0]->sample.pcm.data()==pcm);
  loaded=true;
 });
 assert(loadingSamples);
 changed(@"Simulated concurrent edit");
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
 while(!loaded&&deadline.timeIntervalSinceNow>0)
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
 assert(loaded&&!loadingSamples&&engine.voices.size()==2);
 __block bool imported=false;
 loadMedia<SampleData>(@"Import",^(SampleData &sample){
  assert(!NSThread.isMainThread);
  sample=decodeSample(path,sampleRate);
 },^(SampleData &sample){
  assert(NSThread.isMainThread&&!sample.pcm.empty());
  imported=true;
 });
 while(!imported&&deadline.timeIntervalSinceNow>0)
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
 assert(imported&&!loadingSamples);
 // More slots than workers, with instrument slots interspersed.
 auto rows=[NSMutableArray array];
 for(unsigned i=0;i<17;i++)[rows addObject:i%3?@{@"kind":@"sample",@"source":path}:@{@"kind":@"au"}];
 auto ordered=loadSamples(rows,rate);
 assert(ordered.size()==rows.count);
 for(size_t i=0;i<ordered.size();i++){
  if(i%3)assert(ordered[i].pcm==engine.voices[0]->sample.pcm);
  else assert(ordered[i].pcm.empty());
 }
 @try{loadSamples(invalid.tracks,rate);assert(false);}
 @catch(NSException *e){assert([engine.project.document isEqual:next.document]);}
 engine.removeTrack(1);
 puts("PASS: async load, stale project rejection, missing file and buffer transfer");
 while(engine.voices.size()<32)engine.addTrack(path,@"sample");
 for(unsigned i=0;i<engine.voices.size();i++){
  engine.voices[i]->playing=true;
  engine.voices[i]->sample.pcm.resize(2*48000);
 }
 assert(engine.transport.playLoop(0,48000));
 ring.configure(48000*30);
 auto io=(AudioBufferList*)&buf;
 assert(mixTracks(nullptr,nullptr,257,io)==kAudio_ParamError);
 assert(mixTracks(nullptr,nullptr,blockLimit+1,io)==kAudioUnitErr_TooManyFramesToProcess);
 using Clock=std::chrono::steady_clock;
 for(unsigned n:{64u,128u,256u}){
  std::vector<double> times(3000);
  for(auto &elapsed:times){
   auto t=Clock::now();
   assert(!render(nullptr,nullptr,nullptr,0,n,io));
   elapsed=std::chrono::duration<double,std::micro>(Clock::now()-t).count();
   for(unsigned i=0;i<n;i++)assert(left[i]==0&&right[i]==0);
  }
  std::sort(times.begin(),times.end());
  double deadline=n*1e6/48000;
  printf("32 sample tracks, %u frames: p99 %.1f us, max %.1f us, budget %.1f us, misses %td\n",
         n,times[2970],times.back(),deadline,times.end()-std::upper_bound(times.begin(),times.end(),deadline));
 }
 engine.transport.clearLoop();
 // Solo the highest bit of a full graph, then move and retire that exact node.
 auto last=engine.voices[31];
 auto neighbor=engine.voices[30];
 for(auto track:{last,neighbor}){
  track->sample.pcm[0]=track->sample.pcm[1]=.5f;
  track->mix.gain=1;track->mix.solo=true;
 }
 last->mix.pan=1;neighbor->mix.pan=-1;
 auto firstSample=[&]{
  engine.transport.stop();engine.transport.play();
  assert(!mixTracks(nullptr,nullptr,1,io));
 };
 firstSample();assert(left[0]==.5f&&right[0]==.5f);
 neighbor->mix.mute=true;
 firstSample();assert(left[0]==0&&right[0]==.5f);
 engine.moveTrack(31,0);
 assert(engine.current()==last&&engine.voices[0]==last);
 firstSample();assert(left[0]==0&&right[0]==.5f);
 engine.removeTrack(0);
 firstSample();assert(left[0]==0&&right[0]==0);
 assert(engine.voices.size()==31&&engine.voices[30]==neighbor);
 puts("PASS: full graph solo, mute, pan, stable move and removal");
 engine.shutdown();
 assert(!engine.voices.size()&&!engine.current()&&!input.selected);
 engine.shutdown();
 puts("PASS: explicit track teardown before process exit");
}}
