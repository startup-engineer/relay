#include "Sampler.h"
#include "SampleData.h"
#include "Transport.h"
#import "Project.h"
#include "Regions.h"
#include <memory>
#include <unistd.h>

#ifdef RELAY_RUST
#include "LiveAU.h"
static constexpr auto sendInstrumentMIDI=relay_au_midi;
#else
static constexpr auto sendInstrumentMIDI=MusicDeviceMIDIEvent;
#endif

// Fixed capacity, published after setup. No file access, ARC or allocation in mixTracks.
constexpr unsigned blockLimit=8192;
struct Track {
 ClipPlayer player;
 NSString *editingClip=nil; // UI selection by stable placement ID
 NSString *revision=NSUUID.UUID.UUIDString; // Control thread only.
 Instrument instrument;
 NSWindow *window=nil;
 MidiEndpoint port;
 explicit Track(uint64_t id):port(id){}
 MixChannel mix;
 SampleData sample;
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
 Transport::Block timeline;
 const AudioTimeStamp *ts;
 unsigned n;
 float (*scratch)[blockLimit];
 // Clip events use channel 16 on AUs and a separate gated voice owner on samplers.
 static auto sender(Track &v){
  return [&v](unsigned key,unsigned velocity,unsigned offset){
   if(v.sampler)v.sampler->sequence(key,velocity,offset);
   else if(v.instrument.unit){
    v.port.channels|=1u<<15;
    if(sendInstrumentMIDI(v.instrument.unit,velocity?0x9f:0x8f,key,velocity,offset)){
     ++v.port.failures;input.panic=true;
    }
   }
  };
 }
 template<class Tracks>
 unsigned prepare(const Tracks &voices,unsigned count){
  const auto block=liveBlock(ts,n);
  const bool reset=input.panic.load();
  for(unsigned i=0;i<count;++i)
   voices[i]->player.begin(timeline,rate,reset,sender(*voices[i]));
  input.render(block,count,[&](unsigned i)->MidiEndpoint&{return voices[i]->port;},
   [&](unsigned i,unsigned s,unsigned d,unsigned value,unsigned offset){
    voices[i]->player.until(offset+1,sender(*voices[i]));
    if(auto *sampler=voices[i]->sampler.get()){
     sampler->midi(s,d,value,offset);
     return OSStatus(noErr);
    }
    auto au=voices[i]->instrument.unit;
    return au?sendInstrumentMIDI(au,s,d,value,offset):kAudio_ParamError;
   });
  unsigned solos=0;
  for(unsigned i=0;i<count;++i)if(voices[i]->mix.solo.load())solos|=1u<<i;
  return solos;
 }
 TrackSignal source(Track &v){
  v.player.until(n,sender(v));
  float *a=scratch[0],*b=scratch[1];
  if(v.instrument.unit){
#ifdef RELAY_RUST
   const auto status=relay_au_render(v.instrument.unit,ts,n,a,b);
   v.error=status==1?noErr:status;
   if(status){v.mix.peak=0;return {};}
#else
   struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,n*4,a},{1,n*4,b}}};
   AudioUnitRenderActionFlags f=0;
   OSStatus e=AudioUnitRender(v.instrument.unit,&f,ts,0,n,(AudioBufferList*)&buf);
   v.error=e;
   if(e||(f&kAudioUnitRenderAction_OutputIsSilence)){v.mix.peak=0;return {};}
   a=(float*)buf.ch[0].mData;b=(float*)buf.ch[1].mData;
   if(!a||!b)return {};
#endif
  }else{
   if(timeline.rewind){v.position=0;v.sampler->stop();}
   const bool idle=v.sampler->idle();
   if(timeline.running&&v.regions.loop){
    v.regions.read(v.sample.pcm.data(),timeline.start,a,b,n);
   }else if(timeline.running&&v.playing.load()){
#ifdef RELAY_RUST
    v.position=2*relay_loop(v.sample.pcm.data(),v.length(),timeline.start,a,b,n);
#else
    v.position=2*v.sample.readLoop(timeline.start,a,b,n);
#endif
   }else if(idle){
    v.mix.peak.store(0,std::memory_order_relaxed);
    return {};
   }else{
    std::fill_n(a,n,0);std::fill_n(b,n,0);
   }
   if(!idle)v.sampler->render(v.sample.pcm.data(),v.length(),a,b,n,unsigned(rate*.001));
  }
  return {a,b,v.mix.mute.load()?0.f:v.mix.gain.load(),v.mix.pan.load()};
 }
};

// Additions publish fully prepared tracks. Destructive changes require exclusive render access.
struct Engine {
 Transport transport;
 RelayProject *project=nil;
 std::atomic<uint64_t> nextID{1};
 TrackGraph voices;
 GraphOutput audio;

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

float scratch[2][blockLimit];
std::atomic<float> masterPeak{0};
MeterPeak masterMeters[2];
OSStatus mixTracks(AudioUnitRenderActionFlags*,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 if(n>blockLimit||io->mNumberBuffers!=2)return kAudioUnitErr_TooManyFramesToProcess;
 float *left=(float*)io->mBuffers[0].mData,*right=(float*)io->mBuffers[1].mData;
 if(!left||!right||io->mBuffers[0].mDataByteSize<n*sizeof(float)||
    io->mBuffers[1].mDataByteSize<n*sizeof(float))return kAudio_ParamError;
 RenderBlock block{transport.advance(n,ts&&(ts->mFlags&kAudioTimeStampHostTimeValid)?ts->mHostTime:0),ts,n,scratch};
#ifdef RELAY_RUST
 const auto [highL,highR]=voices.render(block,n,left,right);
#else
 std::fill_n(left,n,0);std::fill_n(right,n,0);
 unsigned count=voices.size();
 bool solo=block.prepare(voices,count)!=0;
 for(unsigned i=0;i<count;i++){
  auto &v=*voices[i];
  auto signal=block.source(v);
  if(signal.left)v.mix.sum(signal.left,signal.right,left,right,n,solo);
 }
 float highL=0,highR=0;
 for(unsigned j=0;j<n;j++){
  highL=std::max(highL,std::abs(left[j]));
  highR=std::max(highR,std::abs(right[j]));
  left[j]=std::clamp(left[j],-1.f,1.f);right[j]=std::clamp(right[j],-1.f,1.f);
 }
#endif
 masterPeak=std::max(highL,highR);
 masterMeters[0].publish(highL);masterMeters[1].publish(highR);
 return noErr;
}
NSInteger selected(){return project.selectedIndex;}
Track *current(){
 NSInteger i=selected();
 return i==NSNotFound?nullptr:voices[i];
}
void focusTrack(){
 Track *v=current();
 input.selected=v?v->port.id:0;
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
 Clip clip;
 require([project update:i values:@{@"clip":doc?:NSNull.null} preparedClip:&clip],@"Invalid MIDI clip. Check bounds, overlapping placements or notes, and the 256 notes per clip limit.");
 ++voices[i]->laneRevision;
 voices[i]->revision=NSUUID.UUID.UUIDString;
 voices[i]->player.publish(clip);
}
void setBpm(unsigned bpm){
 require(transport.setTempo(bpm),@"Tempo must be 30–300 BPM");
 project.bpm=bpm;
}
// Preparation can overlap playback. Only the ID allocator is shared.
std::unique_ptr<Track> prepareTrack(NSDictionary *t,SampleData *prepared=nullptr,double sampleRate=rate){
 auto v=std::make_unique<Track>(nextID++);syncMix(*v,t);
 if(t[@"clip"]){
  Clip clip;require(decodeClip(t[@"clip"],clip),@"Invalid clip");
  v->player.publish(clip);
 }
 if([t[@"kind"] isEqual:@"sample"]){
  v->sample=prepared?std::move(*prepared):decodeSample(t[@"source"],sampleRate);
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
  require(v->edit(map),@"Invalid slice boundaries or keyboard range");
  v->playing=[t[@"loopEnabled"] boolValue];
  v->sampler->choke=[t[@"choke"] boolValue];
 }
 else{
  auto &au=v->instrument;
  au.load(t[@"source"]);
  require(au.desc.componentType==kAudioUnitType_MusicDevice,@"Choose an AU instrument");
  au.initUnit(sampleRate);
  if(t[@"state"])au.restore(t[@"state"]);
  for(NSString *key in t[@"overrides"]){
   au.setParam(key.intValue,[t[@"overrides"][key] floatValue]);
   au.edits[key]=@YES;
  }
 }
 return v;
}
void addTrack(NSString *source,NSString *kind,SampleData *prepared=nullptr){
 require(project.tracks.count<32,@"Maximum 32 tracks");
 auto t=[RelayProject newTrack:source kind:kind];
 appendTrack(t,prepareTrack(t,prepared));
}
void appendTrack(NSDictionary *t,std::unique_ptr<Track> v){
 require(project.tracks.count<32,@"Maximum 32 tracks");
 require([project append:t],@"Invalid track");
 voices.append(std::move(v));focusTrack();
}
NSData *projectData(){
  // AU state belongs to the plug-in. Capture into a detached save snapshot.
  NSMutableDictionary *doc=[project.document mutableCopy];
  NSMutableArray *rows=[project.tracks mutableCopy];
  for(unsigned i=0;i<voices.size();i++){
   if(voices[i]->sampler)continue;
   auto &au=voices[i]->instrument;
   NSMutableDictionary *t=[rows[i] mutableCopy];t[@"state"]=au.snapshot();
   NSMutableDictionary *values=[NSMutableDictionary dictionary];
   for(NSString *k in au.edits)values[k]=@(au.get(k.intValue));
   t[@"overrides"]=values;rows[i]=t;
  }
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
 require(!next.arrangement||validArrangement(next.arrangement),@"Invalid arrangement loop");
 RegionSources *media=loadRegionSources(next.tracks,sampleRate);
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
 TrackGraph retired;
 // Retain the old document until its tracks have left the render graph.
 RelayProject *oldProject __attribute__((objc_precise_lifetime))=project;
 publishGraph([&]{
  input.selected=0;
  input.clear();
  transport.stop();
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
 voices.swap(retired);
 project=[RelayProject new];
}
// Move document rows and their existing render objects together. The selected
// track ID, MIDI endpoints, active voices and AU editors all retain identity.
void moveTrack(unsigned from,unsigned to){
 require(from<voices.size()&&to<voices.size(),@"Unknown track position");
 if(from==to)return;
 publishGraph([&]{
  [project move:from to:to];
  voices.move(from,to);
 });
}
void removeTrack(NSInteger i){
  require(i>=0&&i<voices.size(),@"Unknown track");
  std::unique_ptr<Track> retired;
  publishGraph([&]{
   if(i==selected())input.selected=0;
   [project remove:unsigned(i)];
   retired=voices.remove(unsigned(i));
   focusTrack();
  });
}
};
static Engine engine;
static OSStatus mixTracks(AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 return engine.mixTracks(flags,ts,n,io);
}
