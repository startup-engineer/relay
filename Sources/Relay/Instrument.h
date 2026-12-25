#pragma once
// Each AU owns its parameter catalog, editor factory and snapshot overrides.
// Only the standalone offline probe may use the direct factory fallback.
struct Instrument {
 AudioUnit unit=nullptr;
 AudioComponentPlugInInterface *direct=nullptr;
 AudioComponentDescription desc{};
 NSString *plugin=nil;
 NSArray *params=nil;
 NSMutableDictionary *edits=[NSMutableDictionary dictionary];
 id<AUCocoaUIBase> factory=nil;
 // Borrowed from the track's published automation plan. The control thread
 // snapshots manual values here even while ClassInfo reflects live playback.
 struct Automation {
  std::vector<std::pair<UInt32,float>> bases;
  virtual void render(unsigned n) noexcept=0;
 protected:
  ~Automation()=default;
 };
 Automation *automation=nullptr;
 Instrument()=default;
 Instrument(const Instrument&)=delete;
 ~Instrument(){
  factory=nil;
  if(unit){
   if(latencyRate)AudioUnitRemovePropertyListenerWithUserData(unit,kAudioUnitProperty_Latency,latencyNotice,this);
   auto timing=uiStats.measure(DesktopStats::Dispose);
   AudioUnitUninitialize(unit);AudioComponentInstanceDispose(unit);
  }
 }

template <typename R,typename... T,typename... A>
OSStatus invoke(int selector,R (*fn)(AudioUnit,T...),AudioUnit u,A... args) const{
 if(!direct)return fn(u,args...);
 auto method=reinterpret_cast<R(*)(void*,T...)>(direct->Lookup(selector));
 return method?method(direct,args...):kAudio_UnimplementedError;
}
private:
 // Instrument sources and insert effects share the same AU timing protocol.
 // The property listener may run on the render thread. Only signal there.
 double latencyRate=0;
 std::atomic<uint64_t> reported{0},applied{0};
 uint64_t measured=0;
 unsigned latencyFrames=0,measuredFrames=0;
 static void latencyNotice(void *context,AudioUnit,AudioUnitPropertyID,AudioUnitScope,AudioUnitElement) noexcept {
  static_cast<Instrument*>(context)->invalidateLatency();
 }
public:
 double seconds(AudioUnitPropertyID key) const{
  Float64 value=0;
  UInt32 size=sizeof(value);
  auto status=invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,key,kAudioUnitScope_Global,0,&value,&size);
  if(status==kAudioUnitErr_InvalidProperty)return 0;
  check(status,@"Read AU timing");
  require(size==sizeof(value)&&std::isfinite(value)&&value>=0,@"Invalid AU timing");
  return value;
 }
 void observeLatency(double sampleRate){
  if(unit)check(AudioUnitAddPropertyListener(unit,kAudioUnitProperty_Latency,latencyNotice,this),@"Observe AU latency");
  latencyRate=sampleRate;
  refreshLatency();acknowledgeLatency();
 }
 unsigned latency() const noexcept{return latencyFrames;}
 void invalidateLatency() noexcept {reported.fetch_add(1);}
 bool latencyChanged() const noexcept{return reported.load()!=applied.load();}
 // Measure on the control thread, acknowledge only during publication.
 // Notifications arriving during preparation must survive that publication.
 unsigned refreshLatency(){
  auto revision=reported.load();
  double frames=std::round(seconds(kAudioUnitProperty_Latency)*latencyRate);
  require(frames<=UINT32_MAX,@"AU latency exceeds supported range");
  measured=revision;
  return measuredFrames=unsigned(frames);
 }
 void acknowledgeLatency() noexcept {latencyFrames=measuredFrames;applied.store(measured);}

void load(NSString *name){
 require(name.length && [name isEqual:name.lastPathComponent],@"Use a component basename");
 plugin=name;
 NSString *path=[NSString stringWithFormat:@"/Library/Audio/Plug-Ins/Components/%@.component",name];
 NSBundle *bundle=[NSBundle bundleWithPath:path];
 NSDictionary *meta=[bundle.infoDictionary[@"AudioComponents"] firstObject];
 require(meta!=nil,@"Missing AUv2 metadata");
 desc={code(meta[@"type"]),code(meta[@"subtype"]),code(meta[@"manufacturer"]),0,0};
 AudioComponent c=AudioComponentFindNext(nullptr,&desc);
 if(!c){
  void *lib=dlopen(bundle.executablePath.fileSystemRepresentation,RTLD_NOW);
  require(lib!=nullptr,@"Cannot load component binary");
  NSString *sym=meta[@"factoryFunction"];require(sym.length,@"Missing factory name");
  auto factory=(AudioComponentFactoryFunction)dlsym(lib,sym.UTF8String);
  require(factory!=nullptr,@"Cannot find AU factory");
  c=AudioComponentRegister(&desc,(__bridge CFStringRef)meta[@"name"],[meta[@"version"] unsignedIntValue],factory);
  if(!c&&probing){
   direct=factory(&desc);require(direct!=nullptr,@"No AU factory instance");
   AudioComponentInstance noInstance={};check(direct->Open(direct,noInstance),@"Offline open");return;
  }
 }
 require(c!=nullptr,@"Registration failed");
 auto timing=uiStats.measure(DesktopStats::Instantiate);
 check(AudioComponentInstanceNew(c,&unit),@"Instantiate");
}
NSArray *catalog(){
 auto timing=uiStats.measure(DesktopStats::Catalog);
 UInt32 n=0;check(invoke(kAudioUnitGetPropertyInfoSelect,AudioUnitGetPropertyInfo,unit,kAudioUnitProperty_ParameterList,0,0,&n,nullptr),@"List");
 std::vector<UInt32> ids(n/4);
 if(n)check(invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ParameterList,0,0,ids.data(),&n),@"IDs");
 NSMutableArray *out=[NSMutableArray array];
 for(auto i:ids){
  AudioUnitParameterInfo p={};UInt32 size=sizeof(p);
  if(invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ParameterInfo,0,i,&p,&size))continue;
  NSString *label=(p.flags&kAudioUnitParameterFlag_HasCFNameString)&&p.cfNameString?[(__bridge NSString*)p.cfNameString copy]:[NSString stringWithUTF8String:p.name];
  if(p.cfNameString&&(p.flags&kAudioUnitParameterFlag_CFNameRelease))CFRelease(p.cfNameString);
  if(!std::isfinite(p.minValue)||!std::isfinite(p.maxValue))continue;
  bool writable=p.flags&kAudioUnitParameterFlag_IsWritable;
  bool automated=writable&&(p.flags&kAudioUnitParameterFlag_IsReadable)&&
     !(p.flags&(kAudioUnitParameterFlag_NonRealTime|kAudioUnitParameterFlag_MeterReadOnly))&&p.minValue<p.maxValue;
  bool discrete=p.unit==kAudioUnitParameterUnit_Boolean||p.unit==kAudioUnitParameterUnit_Indexed;
  bool ramp=automated&&!discrete&&(p.flags&kAudioUnitParameterFlag_CanRamp);
  [out addObject:@{@"id":@(i),@"name":label?:@"?",@"min":@(p.minValue),@"max":@(p.maxValue),
                   @"unit":@(p.unit),@"write":@(writable),@"automatable":@(automated),
                   @"discrete":@(discrete),@"ramp":@(ramp)}];
 }
 return out;
}
float get(UInt32 i){float v;check(invoke(kAudioUnitGetParameterSelect,AudioUnitGetParameter,unit,i,0,0,&v),@"Read");return v;}
NSDictionary *readParam(UInt32 i){
 float v=get(i);AudioUnitParameterStringFromValue s={i,&v,nullptr};UInt32 n=sizeof(s);
 NSString *label=@"";
 if(!invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ParameterStringFromValue,0,0,&s,&n)&&s.outString)label=CFBridgingRelease(s.outString);
 return @{@"id":@(i),@"value":@(v),@"display":label};
}
NSDictionary *writableParam(UInt32 i){
 for(NSDictionary *p in params)if([p[@"id"] unsignedIntValue]==i){
  require([p[@"write"] boolValue],@"Parameter is read-only");
  return p;
 }
 require(false,@"Unknown parameter");return nil;
}
static void validateParam(NSDictionary *p,float v){
 require(v>=[p[@"min"] floatValue]&&v<=[p[@"max"] floatValue],@"Outside writable range");
}
void setParam(UInt32 i,float v){setParam(writableParam(i),v);}
void setParam(NSDictionary *p,float v){
 validateParam(p,v);
 UInt32 i=[p[@"id"] unsignedIntValue];
 check(invoke(kAudioUnitSetParameterSelect,AudioUnitSetParameter,unit,i,0,0,v,0),@"Write");
}
NSDictionary *snapshot(){
 auto timing=uiStats.measure(DesktopStats::Snapshot);
 CFPropertyListRef state=nullptr;UInt32 n=sizeof(state);
 check(invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ClassInfo,0,0,&state,&n),@"Snapshot");
 require(state!=nullptr,@"Empty state");return CFBridgingRelease(state);
}
void restore(NSDictionary *state){
 auto timing=uiStats.measure(DesktopStats::Restore);
 require([state isKindOfClass:NSDictionary.class]&&(direct||([state[@"subtype"] unsignedIntValue]==desc.componentSubType&&[state[@"manufacturer"] unsignedIntValue]==desc.componentManufacturer)),@"Snapshot belongs to another plugin");
 CFPropertyListRef value=(__bridge CFPropertyListRef)state;
 check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_ClassInfo,0,0,&value,sizeof(value)),@"Restore");
}
void initUnit(double sampleRate=rate){
 AudioStreamBasicDescription fmt={sampleRate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
 if(desc.componentType!=kAudioUnitType_MusicDevice)check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_StreamFormat,1,0,&fmt,sizeof(fmt)),@"Stereo input");
 check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_StreamFormat,2,0,&fmt,sizeof(fmt)),@"Stereo output");
 {
  auto timing=uiStats.measure(DesktopStats::Initialize);
  check(invoke(kAudioUnitInitializeSelect,AudioUnitInitialize,unit),@"Initialize");
 }
 params=catalog();
}
NSDictionary *probe(){
 NSMutableDictionary *r=[@{@"plugin":plugin,@"parameters":@(params.count),@"mode":direct?@"offline":@"system"} mutableCopy];
 @try{
 auto state=snapshot();
 NSData *data=[NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
 require(data.length>0,@"State not serializable");
 r[@"stateBytes"]=@(data.length);
 for(NSDictionary *p in params){
  if(![p[@"write"] boolValue])continue;
  UInt32 i=[p[@"id"] unsignedIntValue];float lo=[p[@"min"] floatValue],hi=[p[@"max"] floatValue];
  if(hi-lo<0.5)continue;
  float before=get(i);if(!std::isfinite(before))continue;
  setParam(i,before>(hi+lo)/2?lo:hi);
  float changed=get(i);
  restore([NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil]);
  float after=get(i);
  r[@"test"]=@{@"name":p[@"name"],@"before":@(before),@"changed":@(changed),@"after":@(after)};
  r[@"verified"]=@(fabs(after-before)<0.0001&&fabs(changed-before)>0.0001);
  break;
 }
 }@catch(NSException *e){r[@"error"]=e.reason;}
 return r;
}
NSWindow *editor(){
 auto timing=uiStats.measure(DesktopStats::Editor);
 UInt32 n=0;check(AudioUnitGetPropertyInfo(unit,kAudioUnitProperty_CocoaUI,0,0,&n,nullptr),@"Cocoa UI");
 require(n>=sizeof(AudioUnitCocoaViewInfo),@"No AU editor");
 std::vector<char> bytes(n);auto info=(AudioUnitCocoaViewInfo*)bytes.data();
 check(AudioUnitGetProperty(unit,kAudioUnitProperty_CocoaUI,0,0,info,&n),@"Editor info");
 NSBundle *bundle=[NSBundle bundleWithURL:(__bridge NSURL*)info->mCocoaAUViewBundleLocation];
 [bundle load];

 factory=[[[bundle classNamed:(__bridge NSString*)info->mCocoaAUViewClass[0]] alloc] init];
 NSView *view=[factory uiViewForAudioUnit:unit withSize:NSMakeSize(980,720)];
 require(view!=nil,@"Cannot open editor");
 NSWindow *window;
 window=[[NSWindow alloc] initWithContentRect:view.bounds styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
 window.releasedWhenClosed=NO;
 window.title=[@"Relay  /  " stringByAppendingString:plugin];
 window.contentView=view;[window center];[window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
 if(!desktop)[[NSNotificationCenter defaultCenter]addObserverForName:NSWindowWillCloseNotification object:window queue:nil usingBlock:^(NSNotification*){quitting=true;}];
 return window;
}
NSString *slot(NSString *name){
 require([name isKindOfClass:NSString.class]&&name.length&&name.length<=48&&[name rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location==NSNotFound,@"Use an alphanumeric slot");
 return local([NSString stringWithFormat:@"%@-%@-%@.plist",plugin,probing?@"offline":@"live",name]);
}

// Opaque plug-in state can include the last scheduled value. Apply these
// manual values after restoring ClassInfo without promoting them to edits.
void saveParameters(NSMutableDictionary *row){
 NSMutableDictionary *values=[NSMutableDictionary dictionary];
 NSMutableDictionary *defaults=[NSMutableDictionary dictionary];
 if(automation)for(auto [parameter,value]:automation->bases){
  NSString *key=@(parameter).stringValue;
  (edits[key]?values:defaults)[key]=@(value);
 }
 for(NSString *key in edits)if(!values[key])values[key]=@(get(UInt32(key.longLongValue)));
 row[@"overrides"]=[values copy];
 row[@"automationDefaults"]=defaults.count?[defaults copy]:nil;
}
void restoreParameters(NSDictionary *row){
 NSDictionary *defaults=row[@"automationDefaults"];
 require(!defaults||[defaults isKindOfClass:NSDictionary.class],@"Invalid automation defaults");
 for(NSString *key in defaults){
  require([key isKindOfClass:NSString.class]&&[key isEqual:@(UInt32(key.longLongValue)).stringValue]&&
          [defaults[key] isKindOfClass:NSNumber.class]&&!row[@"overrides"][key],@"Invalid automation default");
  setParam(UInt32(key.longLongValue),[defaults[key] floatValue]);
 }
 edits=[NSMutableDictionary dictionary];
 for(NSString *key in row[@"overrides"]){
  setParam(UInt32(key.longLongValue),[row[@"overrides"][key] floatValue]);
  edits[key]=@YES;
 }
}

void save(NSString *name){
 NSMutableDictionary *doc=[@{@"state":snapshot(),@"component":plugin} mutableCopy];
 saveParameters(doc);
 require([doc writeToFile:slot(name) atomically:YES],@"Snapshot save failed");
}
void recall(NSString *name){
 auto state=[NSDictionary dictionaryWithContentsOfFile:slot(name)];
 require([state[@"component"] isEqual:plugin],@"Missing or incompatible snapshot");
 restore(state[@"state"]);
 restoreParameters(state);
}
id command(NSDictionary *q){
 NSString *op=q[@"op"];UInt32 i=[q[@"id"] unsignedIntValue];
 if([op isEqual:@"status"])return @{@"plugin":plugin,@"parameters":@(params.count),@"audio":@(output!=nullptr),@"rate":@(rate),@"frames":@(frames.load()),@"midiSources":@(midiSourceCount.load()),@"pid":@(getpid())};
 if([op isEqual:@"list"])return params;
 if([op isEqual:@"get"]||[op isEqual:@"set"]){
  require([q[@"id"] isKindOfClass:NSNumber.class],@"Missing ID");
  if([op isEqual:@"set"]){require([q[@"value"] isKindOfClass:NSNumber.class],@"Missing value");setParam(i,[q[@"value"] floatValue]);edits[[q[@"id"] stringValue]]=@YES;}
  return readParam(i);
 }
 if([op isEqual:@"save"])save(q[@"slot"]);
 else if([op isEqual:@"restore"])recall(q[@"slot"]);
 else if([op isEqual:@"capture"])return capture([q[@"seconds"] doubleValue]);
 else if([op isEqual:@"quit"])quitting=true;
 else require(false,@"Unsupported request");
 return @{@"ok":@YES};
}
};
