#pragma once
#include <chrono>

// Called on the headless worker under edit exclusion. Build clean DSP state
// for every pass, sharing the session's immutable media and compiled edits.
// No device callback runs here. The MIDI router is idle and has no sources.
namespace Offline {
// The graph runs from zero even for a late range. Only the requested
// frames consume WAV bytes. Keep 4 KiB clear for the RIFF header.
constexpr unsigned frameBytes=2*sizeof(float);
constexpr uint64_t maxWavFrames=(UINT32_MAX-4096ull-1)/frameBytes;
static NSDictionary *limits(){
 return @{@"maxEndSeconds":@(MediaLimits::arrangementSeconds),@"maxWavFrames":@(maxWavFrames),
          @"bytesPerFrame":@(frameBytes),@"requiresHeadless":@YES};
}

// Resolve the exact range once on the control thread. A song can end
// between two ticks. Only explicit tick ranges round the end to the grid.
struct Range {
 BeatClock clock;
 uint64_t startTick,endTick,begin,end,maxEnd;
 bool wavLimited;
 Range(BeatClock c,uint64_t start,SongEnd stop):
  clock(c),startTick(start),endTick(stop.tick),begin(c.frame(start)),end(stop.frame){
  auto horizon=c.frame(uint64_t(c.bpm)*BeatClock::ppq*MediaLimits::arrangementSeconds/60);
  wavLimited=begin+maxWavFrames<horizon;
  maxEnd=std::min(horizon,begin+maxWavFrames);
 }
 uint64_t maxEndTick()const{return clock.lower(maxEnd+1)-1;}
 NSString *limit()const{return wavLimited?@"wav_capacity":@"render_horizon";}
 NSString *failure()const{
  if(!end)return @"empty_song";
  if(end<=begin||clock.lower(end)!=endTick)return @"invalid_range";
  return end>maxEnd?limit():nil;
 }
 NSDictionary *describe(NSString *revision)const{
  auto code=failure();
  return @{@"revision":revision,@"sampleRate":@(clock.rate),@"bpm":@(clock.bpm),
           @"startTick":@(startTick),@"endTick":@(endTick),@"startFrame":@(begin),@"endFrame":@(end),
           @"maxEndFrame":@(maxEnd),@"maxEndTick":@(maxEndTick()),@"limit":limit(),
           @"fits":@(!code),@"reason":code?:NSNull.null};
 }
};

// AU preset restoration can finish asynchronously. Observe the staged units together
// before computing compensation. Require a quiet interval after the last
// latency notification. A later change during the pass invalidates the file.
static void settle(Engine &mix){
 using namespace std::chrono;
 using Clock=steady_clock;
 std::vector<Instrument *> units;
 for(unsigned i=0;i<mix.voices.size();++i){
  auto &voice=*mix.voices[i];
  if(voice.instrument.unit)units.push_back(&voice.instrument);
  for(auto &fx:voice.rack.devices)units.push_back(&fx->au);
 }
 if(units.empty())return;
 auto stable=Clock::now(),deadline=stable+seconds(2);
 while(Clock::now()-stable<milliseconds(100)){
  require(Clock::now()<deadline,@"AU latency did not stabilize");
  usleep(5000);
  for(auto au:units)if(au->latencyChanged()){
   au->refreshLatency();au->acknowledgeLatency();
   stable=Clock::now();
  }
 }
 for(unsigned i=0;i<mix.voices.size();++i){
  auto &v=*mix.voices[i];
  if(v.rack.devices.empty())continue;
  EffectChain next;
  v.rack.prepare(mix.project.tracks[i][@"inserts"],next);
  v.chain.swap(next);
 }
}

static std::unique_ptr<Engine> stage(){
 auto mix=std::make_unique<Engine>();
 mix->project=engine.project;
 mix->transport.setTempo(engine.project.bpm);
 for(unsigned i=0;i<engine.voices.size();++i){
  auto &original=*engine.voices[i];
  auto voice=mix->prepareTrack(engine.trackDocument(i),nullptr,rate,original.primary);
  voice->regions=original.regions;
  mix->voices.append(std::move(voice));
 }
 settle(*mix);
 auto routes=prepareRoutes(mix->project,mix->voices);
 mix->routes.swap(routes);
 return mix;
}

// Wait outside mixTracks. Its live deadline policy may conceal missing
// pages with silence, which would corrupt a bounce. Verify every read.
struct Streams {
 std::vector<const RegionSchedule *> lanes;
 std::vector<std::pair<const StreamReader *,uint64_t>> readers;
 explicit Streams(const TrackGraph &voices){
  for(unsigned i=0;i<voices.size();++i){
   auto &regions=voices[i]->regions;
   if(!regions.streamed())continue;
   lanes.push_back(&regions);
   for(RegionAsset *asset in regions.sources.allValues)
    if(auto *r=asset->reader.get())readers.emplace_back(r,r->misses());
  }
 }
 void prime(uint64_t frame,unsigned count){
  if(lanes.empty())return;
  auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(10);
  for(;;){
   bool ready=true;
   for(auto lane:lanes)ready&=lane->prime(frame,count);
   if(ready)return;
   require(std::chrono::steady_clock::now()<deadline,@"Timeout reading streamed audio");
   usleep(1000);
  }
 }
 void verify(){
  for(auto [reader,before]:readers)
   require(!reader->failed()&&reader->misses()==before,@"Failed to read streamed audio during render");
 }
};

static float write(Engine &mix,AudioFileID file,uint64_t begin,uint64_t end){
 // Run from zero to reconstruct held notes, automation and effect tails.
 // Trim the aligned graph latency, keeping the requested half-open range.
 begin+=mix.routes.latency();
 end+=mix.routes.latency();
 constexpr unsigned block=512;
 float channels[2][block],interleaved[2*block],peak=0;
 struct {UInt32 count;AudioBuffer buffers[2];} io={2,{{1,sizeof channels[0],channels[0]},{1,sizeof channels[1],channels[1]}}};
 Streams streams(mix.voices);
 mix.transport.play();
 for(uint64_t frame=0;frame<end;frame+=block){
  unsigned count=unsigned(std::min<uint64_t>(block,end-frame));
  streams.prime(frame,count);
  AudioTimeStamp stamp{};
  stamp.mSampleTime=double(frame);
  stamp.mFlags=kAudioTimeStampSampleTimeValid;
  AudioUnitRenderActionFlags flags=0;
  check(mix.mixTracks(&flags,&stamp,count,reinterpret_cast<AudioBufferList *>(&io)),@"Render graph");
  require(mix.transport.position()==frame+count,@"Playback stalled during render");
  for(unsigned i=0;i<mix.voices.size();++i){
   auto &v=*mix.voices[i];
   check(v.error.load(),@"Render instrument");
   if(v.instrument.latencyChanged()||v.chain.errors()||v.port.failures)
    require(false,[NSString stringWithFormat:@"Track %u frame %llu: latency changed %d, insert errors %u, MIDI failures %u",
                  i+1,frame,v.instrument.latencyChanged(),unsigned(v.chain.errors()),v.port.failures.load()]);
  }
  if(frame+count<=begin)continue;
  unsigned first=frame<begin?unsigned(begin-frame):0;
  unsigned samples=0;
  for(unsigned i=first;i<count;++i)for(auto &ch:channels){
   require(std::isfinite(ch[i]),@"Non-finite audio during render");
   peak=std::max(peak,std::abs(ch[i]));
   interleaved[samples++]=ch[i];
  }
  UInt32 bytes=samples*sizeof(float);
  check(AudioFileWriteBytes(file,false,(frame+first-begin)*frameBytes,&bytes,interleaved),@"Write WAV");
  require(bytes==samples*sizeof(float),@"Short WAV write");
 }
 streams.verify();
 return peak;
}
}

static NSDictionary *offlineRender(NSString *path,Offline::Range range){
 require(!range.failure(),@"Invalid render range");
 auto begin=range.begin,end=range.end;
 require(!output&&!engine.transport.running()&&!engine.capture&&!engine.audioPass,@"Render requires an idle headless session");
 require(path.isAbsolutePath&&[path.pathExtension.lowercaseString isEqual:@"wav"]&&
         [path rangeOfString:@"\0"].location==NSNotFound,@"Expected an absolute WAV path");
 require(![NSFileManager.defaultManager fileExistsAtPath:path],@"Render destination already exists");
 auto mix=Offline::stage();
 // A previous panic must not suppress notes at the first sample.
 input.clear();
 NSString *temp=[path.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                 [NSString stringWithFormat:@".relay-%@.wav",NSUUID.UUID.UUIDString]];
 AudioStreamBasicDescription fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,Offline::frameBytes,1,Offline::frameBytes,2,32,0};
 AudioFileID file=nullptr;
 check(AudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:temp],kAudioFileWAVEType,&fmt,0,&file),@"Create WAV");
 float peak=0;
 @try{
  peak=Offline::write(*mix,file,begin,end);
  OSStatus status=AudioFileClose(file);
  file=nullptr;
  check(status,@"Finalize WAV");
  require(renamex_np(temp.fileSystemRepresentation,path.fileSystemRepresentation,RENAME_EXCL)==0,@"Cannot publish WAV without overwriting an existing file");
 }@catch(NSException *e){
  if(file)AudioFileClose(file);
  unlink(temp.fileSystemRepresentation);
  @throw;
 }
 return @{@"path":path,@"frames":@(end-begin),@"channels":@2,@"sampleRate":@(rate),@"peak":@(peak),
          @"startTick":@(range.startTick),@"endTick":@(range.endTick)};
}
