#pragma once
#import <CoreAudioKit/AUGenericView.h>

// Registry lookups and all instance construction happen off the render thread.
// Look up effects by component identity, never a local path or display name.
static NSArray *effectCatalog(){
 AudioComponentDescription match={kAudioUnitType_Effect,0,0,0,kAudioComponentFlag_IsV3AudioUnit};
 NSMutableArray *rows=[NSMutableArray array];
 for(auto component=AudioComponentFindNext(nullptr,&match);component;component=AudioComponentFindNext(component,&match)){
  AudioComponentDescription desc{};
  if(AudioComponentGetDescription(component,&desc)||desc.componentFlags&kAudioComponentFlag_IsV3AudioUnit)continue;
  CFStringRef value=nullptr;
  if(AudioComponentCopyName(component,&value)||!value)continue;
  NSString *name=CFBridgingRelease(value);
  [rows addObject:@{@"type":@(desc.componentType),@"subtype":@(desc.componentSubType),
                    @"manufacturer":@(desc.componentManufacturer),@"name":name}];
 }
 return [rows sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES
                                                       selector:@selector(localizedStandardCompare:)]]];
}

struct Effect {
 NSDictionary *const descriptor;
 NSWindow *window=nil;
 std::atomic<int> error{0};
 std::atomic<uint64_t> failures{0};
private:
 const double sampleRate;
 std::atomic<uint64_t> reported{0},applied{0};
 uint64_t measured=0;
 unsigned latencyFrames=0,measuredFrames=0;
 double nextSample=0;
 // An AU may request writable input by supplying null planes. Never hand
 // it the chain's dry data: failed renders need that exact signal intact.
 struct Input {
  const float *planes[2]{};
  float scratch[2][blockLimit];
  unsigned count=0;
  double start=0;
  static OSStatus pull(void *context,AudioUnitRenderActionFlags *,const AudioTimeStamp *stamp,
                       UInt32 bus,UInt32 n,AudioBufferList *io) noexcept {
   auto &in=*static_cast<Input*>(context);
   if(bus||!in.count||n>in.count||!io||io->mNumberBuffers!=2)return kAudio_ParamError;
   double offset=stamp&&(stamp->mFlags&kAudioTimeStampSampleTimeValid)?stamp->mSampleTime-in.start:0;
   if(!(offset>=0&&offset<=in.count-n)||offset!=std::floor(offset))return kAudio_ParamError;
   for(unsigned c=0;c<2;c++){
    auto &buffer=io->mBuffers[c];
    if(buffer.mNumberChannels!=1)return kAudio_ParamError;
    if(!buffer.mData)buffer.mData=in.scratch[c];
    else if(buffer.mDataByteSize<n*sizeof(float))return kAudio_ParamError;
    buffer.mDataByteSize=n*sizeof(float);
    memcpy(buffer.mData,in.planes[c]+unsigned(offset),buffer.mDataByteSize);
   }
   return noErr;
  }
 } input;
 static void changed(void *context,AudioUnit,AudioUnitPropertyID,AudioUnitScope,AudioUnitElement) noexcept {
  static_cast<Effect*>(context)->invalidateLatency();
 }
 double seconds(AudioUnitPropertyID key) const {
  Float64 value=0;
  UInt32 size=sizeof(value);
  auto status=AudioUnitGetProperty(au.unit,key,kAudioUnitScope_Global,0,&value,&size);
  if(status==kAudioUnitErr_InvalidProperty)return 0;
  check(status,@"Read effect timing");
  require(size==sizeof(value)&&std::isfinite(value)&&value>=0,@"Invalid effect timing");
  return value;
 }
 bool fail(OSStatus status) noexcept {
  error.store(status,std::memory_order_relaxed);
  failures.fetch_add(1,std::memory_order_relaxed);
  return false;
 }
 bool render(const AudioTimeStamp *stamp,unsigned n,const float *left,const float *right,
             float *outL,float *outR,bool panic) noexcept {
  if(n>blockLimit||!left||!right||!outL||!outR)return fail(kAudio_ParamError);
  if(panic){
   auto status=AudioUnitReset(au.unit,kAudioUnitScope_Global,0);
   if(status)return fail(status);
  }
  if(latencyChanged())return false;
  if(!n)return true;
  AudioTimeStamp time=stamp?*stamp:AudioTimeStamp{};
  if(!(time.mFlags&kAudioTimeStampSampleTimeValid)){
   time.mFlags|=kAudioTimeStampSampleTimeValid;
   time.mSampleTime=nextSample;
  }
  nextSample=time.mSampleTime+n;
  const UInt32 bytes=n*sizeof(float);
  struct {UInt32 size;AudioBuffer planes[2];} output{2,{{1,bytes,outL},{1,bytes,outR}}};
  input.planes[0]=left;input.planes[1]=right;
  input.start=time.mSampleTime;input.count=n;
  AudioUnitRenderActionFlags flags=0;
  OSStatus status=AudioUnitRender(au.unit,&flags,&time,0,n,reinterpret_cast<AudioBufferList*>(&output));
  input.count=0;
  if(status)return fail(status);
  if(latencyChanged())return false;
  if(flags&kAudioUnitRenderAction_OutputIsSilence){
   memset(outL,0,bytes);memset(outR,0,bytes);
  }else{
   if(output.size!=2)return fail(kAudio_ParamError);
   for(unsigned c=0;c<2;c++){
    auto &buffer=output.planes[c];
    auto dst=c?outR:outL;
    if(!buffer.mData||buffer.mDataByteSize<bytes||buffer.mNumberChannels!=1)return fail(kAudio_ParamError);
    if(buffer.mData!=dst)memcpy(dst,buffer.mData,bytes);
   }
  }
  error.store(noErr,std::memory_order_relaxed);
  return true;
 }
public:
 Instrument au; // destroyed before input storage and latency flag
 Effect(NSDictionary *row,double rate):descriptor([row copy]),sampleRate(rate){
  au.plugin=row[@"name"];
  au.desc={[row[@"type"] unsignedIntValue],[row[@"subtype"] unsignedIntValue],
           [row[@"manufacturer"] unsignedIntValue],0,kAudioComponentFlag_IsV3AudioUnit};
  require(au.desc.componentType==kAudioUnitType_Effect&&au.desc.componentSubType&&au.desc.componentManufacturer,
          @"Expected an AUv2 effect");
  auto component=AudioComponentFindNext(nullptr,&au.desc);
  require(component!=nullptr,@"Effect not installed");
  {
   auto timing=uiStats.measure(DesktopStats::Instantiate);
   check(AudioComponentInstanceNew(component,&au.unit),@"Instantiate effect");
  }
  UInt32 maxFrames=blockLimit;
  check(AudioUnitSetProperty(au.unit,kAudioUnitProperty_MaximumFramesPerSlice,kAudioUnitScope_Global,0,
                             &maxFrames,sizeof(maxFrames)),@"Configure effect block size");
  AURenderCallbackStruct callback={Input::pull,&input};
  check(AudioUnitSetProperty(au.unit,kAudioUnitProperty_SetRenderCallback,kAudioUnitScope_Input,0,
                             &callback,sizeof(callback)),@"Connect effect input");
  au.initUnit(rate);
  if(row[@"state"])au.restore(row[@"state"]);
  for(NSString *key in row[@"overrides"]){
   au.setParam(UInt32(key.longLongValue),[row[@"overrides"][key] floatValue]);
   au.edits[key]=@YES;
  }
  check(AudioUnitAddPropertyListener(au.unit,kAudioUnitProperty_Latency,changed,this),@"Observe effect latency");
  refreshLatency();acknowledgeLatency();
 }
 ~Effect(){
  AudioUnitRemovePropertyListenerWithUserData(au.unit,kAudioUnitProperty_Latency,changed,this);
  [window orderOut:nil];window.contentView=nil;
 }
 static bool process(void *context,const AudioTimeStamp *stamp,unsigned n,const float *left,const float *right,
                     float *outL,float *outR,bool panic) noexcept {
  return static_cast<Effect*>(context)->render(stamp,n,left,right,outL,outR,panic);
 }
 unsigned latency() const noexcept{return latencyFrames;}
 void invalidateLatency() noexcept {reported.fetch_add(1);}
 bool latencyChanged() const noexcept{return reported.load()!=applied.load();}
 // Query on the control thread when preparing a plan, never in render().
 unsigned refreshLatency(){
  auto revision=reported.load();
  double frames=std::round(seconds(kAudioUnitProperty_Latency)*sampleRate);
  require(frames<=UINT32_MAX,@"Effect latency exceeds supported range");
  measured=revision;
  return measuredFrames=unsigned(frames);
 }
 // Call only inside successful plan publication. A newer notification
 // arriving during preparation keeps the effect on the dry path.
 void acknowledgeLatency() noexcept {latencyFrames=measuredFrames;applied.store(measured);}
 double tailSeconds() const{return seconds(kAudioUnitProperty_TailTime);}
 NSDictionary *snapshot(){
  NSMutableDictionary *row=[descriptor mutableCopy];
  row[@"state"]=au.snapshot();
  NSMutableDictionary *overrides=[NSMutableDictionary dictionary];
  for(NSString *key in au.edits)overrides[key]=@(au.get(UInt32(key.longLongValue)));
  row[@"overrides"]=overrides;
  auto result=CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)row,kCFPropertyListImmutable);
  require(result,@"Cannot archive effect state");
  return CFBridgingRelease(result);
 }
 NSWindow *openEditor(){
  if(window){[window makeKeyAndOrderFront:nil];return window;}
  UInt32 size=0;
  if(!AudioUnitGetPropertyInfo(au.unit,kAudioUnitProperty_CocoaUI,kAudioUnitScope_Global,0,&size,nullptr)
      &&size>=sizeof(AudioUnitCocoaViewInfo))return window=au.editor();
  auto view=[[AUGenericView alloc]initWithAudioUnit:au.unit];
  require(view!=nil,@"Effect has no usable editor");
  window=[[NSWindow alloc]initWithContentRect:view.bounds styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable
                                      backing:NSBackingStoreBuffered defer:NO];
  window.releasedWhenClosed=NO;
  window.title=au.plugin;window.contentView=view;
  [window center];[window makeKeyAndOrderFront:nil];
  return window;
 }
};
