#include "Sampler.h"
#include "SampleData.h"
#include "Transport.h"
#include "TakeCapture.h"
#include "AudioPass.h"
#include "AudioInput.h"
#import "Project.h"
#include "Regions.h"
#include <memory>
#include <unistd.h>

#include "LiveAU.h"
static constexpr auto sendInstrumentMIDI=relay_au_midi;

// Fixed capacity, published after setup. No file access, ARC or allocation in mixTracks.
constexpr unsigned blockLimit=8192;
#include "EffectChain.h"
#include "EffectRack.h"
#include "AUAutomation.h"
struct Track {
 ClipPlayer player;
 ReplayVoices replay;
 NSString *editingClip=nil; // UI selection by stable placement ID
 NSString *revision=NSUUID.UUID.UUIDString; // Control thread only.
 Instrument instrument;
 EffectRack rack;
 EffectChain chain;
 AUAutomation auAutomation;
 bool isReturn=false;
 bool audioLane=false;
 bool midiOnly=false;
 AudioRoute route;
 bool armed=false; // Session state. CoreMIDI sees stable port IDs only.
 NSWindow *window=nil;
 MidiEndpoint port;
 // The graph and a staged history restore can share immutable decoded buffers.
 // Render borrows the C++ reference without touching ARC.
 RegionAsset *const primary;
 SampleData &sample;
 explicit Track(uint64_t id,RegionAsset *asset=nil):port(id),primary(asset?:[RegionAsset new]),sample(primary->sample){}
 MixChannel mix;
 RegionSchedule regions;
 SliceMap slices; // main thread only
 uint64_t laneRevision=0; // main-thread clip and slice edits only
 std::unique_ptr<Sampler> sampler;
 unsigned length() const {return unsigned(sample.pcm.size()/2);}
 bool edit(const SliceMap &map){
  if(!sampler || !map.valid(length()))return false;
  slices=map;++laneRevision;sampler->publish(slices);return true;
 }
 std::atomic<bool> playing{false};
 std::atomic<uint64_t> position{0};
 std::atomic<int> error{0};
 ~Track(){
  [window orderOut:nil];window.contentView=nil;

 }
};
#include "TrackGraph.h"
#include "AutomationTargets.h"
// Control thread only. A stopped output unit is retained for a Play retry.
struct GraphOutput {
 decltype(&AudioOutputUnitStop) stop=AudioOutputUnitStop;
 decltype(&AudioOutputUnitStart) start=AudioOutputUnitStart;
 OSStatus restartError=noErr;
 bool available() const {return output&&!restartError;}
 bool retry(){
  if(restartError&&output)restartError=start(output);
  return restartError==noErr;
 }
};

// One callback borrows the device timestamp and reusable stereo scratch.
struct RenderBlock {
 Transport::Plan plan;
 const AudioTimeStamp *ts;
 unsigned n;
 float (*scratch)[blockLimit];
 bool panic=false;
 InputPair inputPair{};
 bool recordingAudio=false;
 TakeCapture *capture=nullptr;
 // Existing clips and the overdub preview release only their own gates.
 template<bool preview=false>
 static auto sender(Track &v){
  return [&v](unsigned key,unsigned velocity,unsigned offset){
   if constexpr(preview)v.replay.mark(key,velocity);
   if(v.sampler)v.sampler->sequence(key,velocity,offset,preview?Sampler::Gate::Replay:Sampler::Gate::Sequence);
   else if(v.instrument.unit){
    constexpr unsigned channel=preview?14:15;
    v.port.channels|=1u<<channel;
    if(sendInstrumentMIDI(v.instrument.unit,(velocity?0x90:0x80)|channel,key,velocity,offset)){
     ++v.port.failures;input.panic=true;
    }
   }
  };
 }
 template<class Tracks>
 unsigned prepare(const Tracks &voices,unsigned count){
  const auto block=liveBlock(ts,n);
  panic=input.panic.load();
  auto tap=capture?capture->block(plan,n):TakeCapture::Tap{};
  auto *monitor=tap.owner&&tap.owner->replay.token()?&tap.owner->replay:nullptr;
  if(monitor)monitor->begin();
  auto token=monitor&&!panic?monitor->token():0;
  for(unsigned i=0;i<count;++i){
   auto &v=*voices[i];
   v.replay.sync(token&&v.armed?token:0,sender<true>(v));
   v.player.beginPlan(plan,rate,panic||(tap.owner&&tap.owner->replace&&v.armed),sender(v));
  }
  // Merge by device offset. The preview is scheduled once, then fanned
  // out directly so neither recording nor live routing sees it as input.
  unsigned drained=0;
  auto replayUntil=[&](unsigned exclusive){
   if(!monitor||drained>=exclusive)return;
   drained=exclusive;
   monitor->until(tap.frame,exclusive,[&](unsigned key,unsigned velocity,unsigned offset){
    if(panic)return;
    for(unsigned j=0;j<count;++j){
     auto &v=*voices[j];
     if(!v.armed)continue;
     v.player.until(offset+1,sender(v));
     sender<true>(v)(key,velocity,offset);
    }
   });
  };
  input.render(block,count,[&](unsigned i)->MidiEndpoint&{return voices[i]->port;},
   [&](unsigned i,unsigned s,unsigned d,unsigned value,unsigned offset){
    replayUntil(offset+1);
    voices[i]->player.until(offset+1,sender(*voices[i]));
    if(auto *sampler=voices[i]->sampler.get()){
     sampler->midi(s,d,value,offset);
     return OSStatus(noErr);
    }
    auto au=voices[i]->instrument.unit;
    if(voices[i]->midiOnly)return OSStatus(noErr); // Still feed the take recorder.
    return au?sendInstrumentMIDI(au,s,d,value,offset):kAudio_ParamError;
   },tap);
  replayUntil(n);
  if(capture)capture->report();
  unsigned solos=0;
  for(unsigned i=0;i<count;++i)if(voices[i]->mix.solo.load())solos|=1u<<i;
  return solos;
 }
 TrackSignal source(Track &v,const float *inL=nullptr,const float *inR=nullptr){
  v.player.until(n,sender(v));
  v.auAutomation.process(plan,rate,n);
  float *a=scratch[0],*b=scratch[1];
  // Delayed direct and send paths must drain even after the source goes idle.
  auto signal=[&](const float *l,const float *r){return TrackSignal{l,r,v.mix.gain.load(),v.mix.pan.load(),v.mix.mute.load()};};
  if((inputPair.left&&v.route.listens(v.armed))||(recordingAudio&&v.armed&&v.route.feed!=AudioFeed::Midi)){
   // Recorded media is always dry. Monitoring enters the ordinary insert,
   // mixer, automation and send graph. Resampling never feeds itself.
   auto pair=v.route.listens(v.armed)?inputPair.select(v.route.feed):InputPair{};
   if(pair.left){
    std::copy_n(pair.left,n,a);
    std::copy_n(pair.right,n,b);
   }else{
    std::fill_n(a,n,0.f);
    std::fill_n(b,n,0.f);
   }
  }else if(v.isReturn||v.midiOnly){
   if(v.isReturn&&inL&&inR){std::copy_n(inL,n,a);std::copy_n(inR,n,b);}
   else{std::fill_n(a,n,0);std::fill_n(b,n,0);}
  }else if(v.instrument.unit){
   const auto status=relay_au_render(v.instrument.unit,ts,n,a,b);
   v.error=status==1?noErr:status;
   if(status||v.instrument.latencyChanged()){
    if(v.chain.empty()){v.mix.peak=0;return signal(nullptr,nullptr);}
    std::fill_n(a,n,0);std::fill_n(b,n,0);
   }
  }else{
   const auto &timeline=plan.block;
   if(timeline.rewind){v.position=0;v.sampler->stop();}
   const bool idle=v.sampler->idle();
   if(timeline.running&&v.regions.active){
    if(v.regions.streamed())v.regions.prefetchEdits(plan,n+8192);
    plan.read(n,[&](uint64_t frame,unsigned offset,unsigned count){
     v.regions.read(v.sample.pcm.data(),frame,a+offset,b+offset,count);
    });
   }else if(timeline.running&&v.playing.load()){
    unsigned cursor=0;
    plan.read(n,[&](uint64_t frame,unsigned offset,unsigned count){
     cursor=relay_source(v.sample.pcm.data(),v.length(),frame,a+offset,b+offset,count);
     if(frame+count==plan.end)cursor=unsigned(std::min<uint64_t>(plan.start,v.length()));
    });
    v.position=2*cursor;
   }else if(idle&&v.chain.empty()){
    v.mix.peak.store(0,std::memory_order_relaxed);
    return signal(nullptr,nullptr);
   }else{
    std::fill_n(a,n,0);std::fill_n(b,n,0);
   }
   if(!idle&&!v.audioLane)v.sampler->render(v.sample.pcm.data(),v.length(),a,b,n,unsigned(rate*.001));
  }
  if(!v.chain.empty())v.chain.render(ts,n,a,b,scratch[2],scratch[3],panic);
  return signal(a,b);
 }
};

// Additions publish fully prepared tracks. Destructive changes require exclusive render access.
struct Engine {
 Transport transport;
 RelayProject *project=nil;
 std::atomic<uint64_t> nextID{1};
 TrackGraph voices;
 RoutePlan routes;
 GraphOutput audio;
 AudioInput deviceInput;
 float external[2][blockLimit]{};
 AudioPass *audioPass=nullptr;
 TakeCapture *capture=nullptr; // Borrowed only while holding render access.

 // Prepare first, publish while exclusive, then retire old tracks off render.
 // Stop failure precedes the commit. Restart failure cannot undo publication:
 // let the caller finalize revision, save target and UI before any further edit.
 template<class Publish>
 void publishGraph(Publish publish){
  RenderAccess::Claim claim(renderAccess);
  if(claim){publish();return;}
  require(audio.available(),@"Audio engine is busy");
  check(audio.stop(output),@"Stop playback");
  @try{publish();}
  @finally{
   audio.restartError=audio.start(output);
   if(audio.restartError)transport.pause();
  }
 }

unsigned primingFrames=0;
std::atomic<uint64_t> delayedBlocks{0};
bool primePlayback(const Transport::Plan &plan,unsigned n)noexcept{
 bool ready=true;
 for(unsigned i=0;i<voices.size();i++){
  auto &lane=voices[i]->regions;
  if(lane.streamed())plan.read(n,[&](uint64_t frame,unsigned,unsigned count){
   ready&=lane.prime(frame,count);
  });
 }
 // Never wedge the transport if the disk stalls or a pathological edit
 // exceeds cache capacity. After 250 ms report misses and play through.
 if(ready||primingFrames>=rate/4){primingFrames=0;return true;}
 primingFrames+=n;
 ++delayedBlocks;
 return false;
}
float scratch[4][blockLimit]{};
std::atomic<float> masterPeak{0};
MeterPeak masterMeters[2];
OSStatus mixTracks(AudioUnitRenderActionFlags*,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 if(n>blockLimit||io->mNumberBuffers!=2)return kAudioUnitErr_TooManyFramesToProcess;
 float *left=(float*)io->mBuffers[0].mData,*right=(float*)io->mBuffers[1].mData;
 if(!left||!right||io->mBuffers[0].mDataByteSize<n*sizeof(float)||
    io->mBuffers[1].mDataByteSize<n*sizeof(float))return kAudio_ParamError;
 auto stamp=ts&&(ts->mFlags&kAudioTimeStampHostTimeValid)?ts->mHostTime:0;
 auto plan=transport.planWhen(n,stamp,[&](const auto &p){return primePlayback(p,n);});
 RenderBlock block{plan,ts,n,scratch};
 block.capture=capture;
 if(deviceInput.available()&&deviceInput.read(external[0],external[1],n,ts))
  block.inputPair={external[0],external[1]};
 block.recordingAudio=audioPass&&!audioPass->stopping;
 const auto [highL,highR]=voices.render(block,routes,n,left,right);
 if(audioPass&&(plan.block.running||audioPass->stopping||audioPass->length.load()))audioPass->render(block.plan,n,block.inputPair,deviceInput.lagFrames(),{left,right});
 masterPeak=std::max(highL,highR);
 masterMeters[0].publish(highL);masterMeters[1].publish(highR);
 return noErr;
}
NSInteger selected(){return project.selectedIndex;}
Track *current(){
 NSInteger i=selected();
 return i==NSNotFound?nullptr:voices[i];
}
void publishArms(){
 uint64_t ids[32],live[32];
 unsigned count=0;
 for(unsigned i=0;i<voices.size();i++){
  live[i]=voices[i]->port.id;
  if(voices[i]->armed&&voices[i]->route.feed==AudioFeed::Midi)ids[count++]=live[i];
 }
 input.setArmed(ids,count,live,unsigned(voices.size()));
}
void focusTrack(){
 Track *v=current();
 input.selected=v&&!v->isReturn&&v->route.feed==AudioFeed::Midi?v->port.id:0;
 publishArms();
}
static void syncMix(Track &v,NSDictionary *t){
 v.mix.gain=[t[@"gain"] floatValue];v.mix.pan=[t[@"pan"] floatValue];
 v.mix.mute=[t[@"mute"] boolValue];v.mix.solo=[t[@"solo"] boolValue];
}
void updateTrack(unsigned i,NSDictionary *values){
 require([project update:i values:values],@"Invalid track edit");
}
void setMix(unsigned i,NSDictionary *values){
 updateTrack(i,values);
 auto &v=*voices[i];
 auto row=project.tracks[i];
 syncMix(v,row);
 if(values[@"loopEnabled"])v.playing=[row[@"loopEnabled"] boolValue];
}
static NSDictionary *samplerFields(const SliceMap *map,NSNumber *choke){
 NSMutableDictionary *values=[NSMutableDictionary dictionary];
 if(map){
  NSMutableArray *cuts=[NSMutableArray array];
  for(unsigned j=0;j<=map->count;j++)[cuts addObject:@(map->edge[j])];
  values[@"cuts"]=cuts;values[@"rootKey"]=@(map->root);
 }
 if(choke)values[@"choke"]=choke;
 return values;
}
bool applySamplerFields(unsigned i,NSDictionary *values){
 auto &v=*voices[i];
 if(!v.sampler)return false;
 SliceMap map;
 // An absent mapping in an older file means one slice at the default key.
 if(values[@"cuts"]&&values[@"cuts"]!=NSNull.null){
  NSArray *cuts=values[@"cuts"];
  if(cuts.count<2||cuts.count>SliceMap::limit+1)return false;
  map.root=[values[@"rootKey"] unsignedIntValue];
  map.count=unsigned(cuts.count-1);
  for(unsigned j=0;j<cuts.count;j++)map.edge[j]=[cuts[j] doubleValue];
 }
 if(values[@"cuts"]&&!map.valid(v.length()))return false;
 if(![project update:i values:values])return false;
 if(values[@"cuts"])v.edit(map);
 if(values[@"choke"])v.sampler->choke=[project.tracks[i][@"choke"] boolValue];
 return true;
}
bool setSampler(unsigned i,const SliceMap *map,NSNumber *choke){
 if(map&&!map->valid(voices[i]->length()))return false;
 return applySamplerFields(i,samplerFields(map,choke));
}
void setClip(unsigned i,NSDictionary *doc){
 require(i<voices.size(),@"Unknown track");
 PreparedClip clip;
 require([project update:i values:@{@"clip":doc?:NSNull.null} preparedClip:&clip],@"Invalid MIDI clip. Check bounds, overlapping placements or notes, and the 256 notes per clip limit.");
 ++voices[i]->laneRevision;
 voices[i]->revision=NSUUID.UUID.UUIDString;
 voices[i]->player.publishPrepared(clip);
}
void setBpm(unsigned bpm){
 require(transport.setTempo(bpm),@"Tempo must be 30–300 BPM");
 project.bpm=bpm;
}
// Preparation can overlap playback. Only the ID allocator is shared.
std::unique_ptr<Track> prepareTrack(NSDictionary *t,SampleData *prepared=nullptr,double sampleRate=rate,RegionAsset *primary=nil){
 auto v=std::make_unique<Track>(nextID++,primary);syncMix(*v,t);
 if(t[@"inserts"])v->rack.load(t[@"inserts"],sampleRate,v->chain);
 if(t[@"clip"]){
  Clip clip;require(decodeClip(t[@"clip"],clip,false)&&v->player.publish(clip),@"Invalid clip");
 }
 if([t[@"kind"] isEqual:@"return"]){
  v->isReturn=true;
 }else if([t[@"kind"] isEqual:@"sample"]){
  v->audioLane=[t[@"source"] isEqual:audioLaneSource];
  if(v->audioLane)v->route.feed=AudioFeed::Stereo;
  if(!v->audioLane&&!primary)v->sample=prepared?std::move(*prepared):decodeSample(t[@"source"],sampleRate);
  v->sampler=std::make_unique<Sampler>();
  SliceMap map;
  if(t[@"cuts"]){
   NSArray *cuts=t[@"cuts"];
   require([cuts isKindOfClass:NSArray.class]&&cuts.count>=2&&cuts.count<=SliceMap::limit+1,@"Invalid slice count");
   map.count=unsigned(cuts.count-1);
   NSNumber *rootKey=t[@"rootKey"];
   require([rootKey isKindOfClass:NSNumber.class]&&rootKey.doubleValue==rootKey.unsignedIntValue,@"Invalid first key");
   map.root=rootKey.unsignedIntValue;
   for(unsigned j=0;j<cuts.count;j++){
    require([cuts[j] isKindOfClass:NSNumber.class],@"Invalid slice position");
    map.edge[j]=[cuts[j] doubleValue];
   }
  }
  if(!v->audioLane)require(v->edit(map),@"Invalid slice boundaries or keyboard range");
  v->playing=[t[@"loopEnabled"] boolValue];
  v->sampler->choke=[t[@"choke"] boolValue];
 }
 else if([t[@"kind"] isEqual:@"midi"])v->midiOnly=true;
 else{
  auto &au=v->instrument;
  au.load(t[@"source"]);
  require(au.desc.componentType==kAudioUnitType_MusicDevice,@"Choose an AU instrument");
  au.initUnit(sampleRate);
  if(t[@"state"])au.restore(t[@"state"]);
  au.restoreParameters(t);
  au.observeLatency(sampleRate);
 }
 Automation::validateBindings(t[@"automation"],*v);
 AUAutomation plan;
 plan.prepare(t[@"automation"],v->instrument,v->rack,v->auAutomation);
 v->auAutomation.swap(plan);
 return v;
}
void addTrack(NSString *source,NSString *kind,SampleData *prepared=nullptr){
 require(project.tracks.count<32,@"Maximum 32 tracks");
 auto t=[RelayProject newTrack:source kind:kind];
 appendTrack(t,prepareTrack(t,prepared));
}
void appendTrack(NSDictionary *t,std::unique_ptr<Track> v){
 require(project.tracks.count<32,@"Maximum 32 tracks");
 if(!routes.get()&&!v->instrument.latency()&&!v->chain.latency()&&![t[@"sends"] count]&&![t[@"automation"] count]){
  require([project append:t],@"Invalid track");
  voices.append(std::move(v));focusTrack();
  return;
 }
 restoreTrack(t,voices.size(),t[@"id"],std::move(v));
}
// Project save and track removal both need current AU state, including edits
// made directly in a plug-in editor since the last project read.
NSDictionary *trackDocument(unsigned i){
 auto row=project.tracks[i];
 auto &voice=*voices[i];
 bool instrument=[row[@"kind"] isEqual:@"instrument"];
 if(!instrument&&voice.rack.devices.empty())return row;
 NSMutableDictionary *t=[row mutableCopy];
 if(!voice.rack.devices.empty())t[@"inserts"]=voice.rack.state(row[@"inserts"]);
 if(!instrument)return [t copy];
 auto &au=voice.instrument;
 t[@"state"]=au.snapshot();
 au.saveParameters(t);
 return [t copy];
}
NSData *projectData(){
  NSMutableDictionary *doc=[project.document mutableCopy];
  NSMutableArray *rows=[NSMutableArray arrayWithCapacity:voices.size()];
  for(unsigned i=0;i<voices.size();i++)[rows addObject:trackDocument(i)];
  doc[@"tracks"]=rows;
  NSError *err=nil;
  NSData *data=[NSPropertyListSerialization dataWithPropertyList:doc format:NSPropertyListBinaryFormat_v1_0 options:0 error:&err];
  require(data!=nil,err.localizedDescription?:@"Cannot encode project");
  return data;
}
NSData *saveProject(NSString *path){
  NSData *data=projectData();
  NSError *err=nil;
  require([data writeToFile:path options:NSDataWritingAtomic error:&err],err.localizedDescription?:@"Save failed");
  return data;

}
void stageProject(TrackGraph &staged,RelayProject *next,SampleBatch *samples,double sampleRate){
 require(next&&next.tracks.count<=32&&Transport::validTempo(next.bpm),@"Invalid project");
 require(!samples||samples->size()==next.tracks.count,@"Incomplete sample batch");
 require(!next.arrangement||validArrangement(next.arrangement),@"Invalid arrangement clock");
 RegionSources *media=loadRegionSources(next.tracks,sampleRate,next.arrangement,next.bpm);
 for(unsigned i=0;i<next.tracks.count;i++){
  auto voice=prepareTrack(next.tracks[i],samples?&(*samples)[i]:nullptr,sampleRate);
  voice->regions=compileRegions(next.tracks[i][@"regions"],next.arrangement,sampleRate,voice->length(),media);
  staged.append(std::move(voice));
 }
}
void replaceProject(RelayProject *next,SampleBatch *samples=nullptr){
 TrackGraph staged;
 stageProject(staged,next,samples,rate);
 installGraph(next,staged);
}
void installGraph(RelayProject *next,TrackGraph &staged){
 require(next&&staged.size()==next.tracks.count,@"Incomplete project graph");
 auto routing=prepareRoutes(next,staged);
 TrackGraph retired;
 // Retain the old document until its tracks have left the render graph.
 RelayProject *oldProject __attribute__((objc_precise_lifetime))=project;
 publishGraph([&]{
  input.selected=0;
  input.clear();
  transport.clearLoop();
  transport.stop();
  routes.swap(routing);
  voices.swap(staged);
  retired.swap(staged);
  project=next;
  setBpm(next.bpm);
  focusTrack();
  ring.reset();
 });
 (void)oldProject;
}
// Main thread only, after disconnecting MIDI and disposing the output unit.
void shutdown(){
 input.selected=0;
 TrackGraph retired;
 RoutePlan empty;routes.swap(empty);
 voices.swap(retired);
 project=[RelayProject new];
}
// Move document rows and their existing render objects together. The selected
// track ID, MIDI endpoints, active voices and AU editors all retain identity.
void moveTrack(unsigned from,unsigned to){
 require(from<voices.size()&&to<voices.size(),@"Unknown track position");
 if(from==to)return;
 RelayProject *old __attribute__((objc_precise_lifetime))=project;
 auto next=[old draft];
 [next move:from to:to];
 auto nodes=routeNodes(voices);
 auto item=nodes[from];
 nodes.erase(nodes.begin()+from);
 nodes.insert(nodes.begin()+to,item);
 auto routing=prepareRoutes(next,nodes);
 publishGraph([&]{
  voices.move(from,to);
  routes.swap(routing);
  project=next;
 });
}
// Prepare the document separately so a validation or output-stop failure
// never leaves the Rust graph and project at different revisions.
void restoreTrack(NSDictionary *row,unsigned index,NSString *selection,std::unique_ptr<Track> track,NSDictionary *initialClock=nil){
 require(track&&index<=voices.size(),@"Invalid restored track");
 RelayProject *old __attribute__((objc_precise_lifetime))=project;
 auto next=[old draft];
 if(initialClock)next.arrangement=initialClock;
 require([next append:row],@"Invalid restored track document");
 unsigned last=voices.size();
 if(index!=last)[next move:last to:index];
 next.selected=selection;
 auto nodes=routeNodes(voices);
 nodes.insert(nodes.begin()+index,routeNode(*track));
 auto routing=prepareRoutes(next,nodes);
 publishGraph([&]{
  routes.swap(routing);
  voices.append(std::move(track));
  if(index!=last)voices.move(last,index);
  project=next;
  focusTrack();
 });
}
void removeTrack(NSInteger i,NSString *selection=nil,bool removeClock=false){
 require(i>=0&&i<voices.size(),@"Unknown track");
 RelayProject *old __attribute__((objc_precise_lifetime))=project;
 auto next=[old draft];
 [next remove:unsigned(i)];
 if(removeClock){
  for(NSDictionary *row in next.tracks)
   require(!row[@"regions"],@"Other audio regions still use the arrangement clock");
  next.arrangement=nil;
 }
 require(Automation::validRouting(next.tracks),@"Remove sends and automation to this return first");
 if(selection)next.selected=selection;
 auto nodes=routeNodes(voices);
 nodes.erase(nodes.begin()+i);
 auto routing=prepareRoutes(next,nodes);
 std::unique_ptr<Track> retired;
 publishGraph([&]{
  routes.swap(routing);
  if(i==selected())input.selected=0;
  retired=voices.remove(unsigned(i));
  project=next;
  focusTrack();
 });

}
};
static Engine engine;
static OSStatus mixTracks(AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 return engine.mixTracks(flags,ts,n,io);
}
