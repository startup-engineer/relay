#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <CoreMIDI/CoreMIDI.h>
#include <dlfcn.h>
#include <vector>
#include <atomic>
#include <cmath>

static AudioUnit unit,output;
static AudioComponentPlugInInterface *direct;
// Direct AUv2 calls are limited to isolated, offline probes with no editor.
template <typename R,typename... T,typename... A>
static OSStatus invoke(int selector,R (*fn)(AudioUnit,T...),AudioUnit u,A... args){
 if(!direct)return fn(u,args...);
 auto method=reinterpret_cast<R(*)(void*,T...)>(direct->Lookup(selector));
 return method?method(direct,args...):kAudio_UnimplementedError;
}
static bool probing;
static AudioComponentDescription desc;
static NSString *plugin,*root;
static NSArray *params;
static double rate=48000;
static void check(OSStatus s,NSString *step){
 if(s) [NSException raise:@"HostError" format:@"%@ failed (%d)",step,(int)s];
}
static void require(bool ok,NSString *why){if(!ok)[NSException raise:@"HostError" format:@"%@",why];}
static UInt32 code(NSString *s){
 require([s length]==4,@"Expected four-character code");
 UInt32 v=0;for(int i=0;i<4;i++)v=(v<<8)|[s characterAtIndex:i];return v;
}
static NSData *json(id obj){
 NSData *data=[NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
 require(data!=nil,@"Invalid JSON");return data;
}
static void print(id obj){auto data=json(obj);fwrite(data.bytes,1,data.length,stdout);puts("");fflush(stdout);}
static void load(NSString *name){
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
 check(AudioComponentInstanceNew(c,&unit),@"Instantiate");
}
static NSArray *catalog(){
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
  [out addObject:@{@"id":@(i),@"name":label?:@"?",@"min":@(p.minValue),@"max":@(p.maxValue),@"unit":@(p.unit),@"write":@((bool)(p.flags&kAudioUnitParameterFlag_IsWritable))}];
 }
 return out;
}
static float get(UInt32 i){float v;check(invoke(kAudioUnitGetParameterSelect,AudioUnitGetParameter,unit,i,0,0,&v),@"Read");return v;}
static NSDictionary *readParam(UInt32 i){
 float v=get(i);AudioUnitParameterStringFromValue s={i,&v,nullptr};UInt32 n=sizeof(s);
 NSString *label=@"";
 if(!invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ParameterStringFromValue,0,0,&s,&n)&&s.outString)label=CFBridgingRelease(s.outString);
 return @{@"id":@(i),@"value":@(v),@"display":label};
}
static void setParam(UInt32 i,float v){
 for(NSDictionary *p in params)if([p[@"id"] unsignedIntValue]==i){
  require([p[@"write"] boolValue]&&v>=[p[@"min"] floatValue]&&v<=[p[@"max"] floatValue],@"Outside writable range");
  check(invoke(kAudioUnitSetParameterSelect,AudioUnitSetParameter,unit,i,0,0,v,0),@"Write");return;
 }
 require(false,@"Unknown parameter");
}
static NSDictionary *snapshot(){
 CFPropertyListRef state=nullptr;UInt32 n=sizeof(state);
 check(invoke(kAudioUnitGetPropertySelect,AudioUnitGetProperty,unit,kAudioUnitProperty_ClassInfo,0,0,&state,&n),@"Snapshot");
 require(state!=nullptr,@"Empty state");return CFBridgingRelease(state);
}
static void restore(NSDictionary *state){
 require([state isKindOfClass:NSDictionary.class]&&(direct||([state[@"subtype"] unsignedIntValue]==desc.componentSubType&&[state[@"manufacturer"] unsignedIntValue]==desc.componentManufacturer)),@"Snapshot belongs to another plugin");
 CFPropertyListRef value=(__bridge CFPropertyListRef)state;
 check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_ClassInfo,0,0,&value,sizeof(value)),@"Restore");
}
static void initUnit(){
 AudioStreamBasicDescription fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
 if(desc.componentType!=kAudioUnitType_MusicDevice)check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_StreamFormat,1,0,&fmt,sizeof(fmt)),@"Stereo input");
 check(invoke(kAudioUnitSetPropertySelect,AudioUnitSetProperty,unit,kAudioUnitProperty_StreamFormat,2,0,&fmt,sizeof(fmt)),@"Stereo output");
 check(invoke(kAudioUnitInitializeSelect,AudioUnitInitialize,unit),@"Initialize");
 params=catalog();
}
static NSDictionary *probe(){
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
static void run();
static int desktopMain();
static bool desktop;
#include "Midi.h"
static std::atomic<MidiInbox*> midiTarget{nullptr};
static std::atomic<int> midiReaders{0};
static OSStatus mixTracks(AudioUnitRenderActionFlags*,const AudioTimeStamp*,UInt32,AudioBufferList*);
int main(int argc,char **argv){@autoreleasepool{
 @try{
 if(argc<2||!strncmp(argv[1],"-psn",4)||!strcmp(argv[1],"--desktop"))return desktopMain();
 require(argc>=3,@"Usage: relay probe|open COMPONENT");
 probing=!strcmp(argv[1],"probe")||!strcmp(argv[1],"offline");[NSApplication sharedApplication];load(@(argv[2]));
 if(!strcmp(argv[1],"probe")){initUnit();print(probe());}
 else if((probing||!strcmp(argv[1],"open"))&&argc==4){root=@(argv[3]);run();}
 else require(false,@"Invalid command");
 }@catch(NSException *e){print(@{@"error":e.reason?:@"Failed"});_Exit(1);}
 _Exit(0);
}}

// Local control runs on the main run loop. The render callback only copies samples.
static std::vector<float> ring;
static std::atomic<uint64_t> frames{0};
static MIDIClientRef midi;
static MIDIPortRef inputPort;
static int sources;
static OSStatus render(void*,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32,UInt32 n,AudioBufferList *io){
 OSStatus err=desktop?mixTracks(flags,ts,n,io):AudioUnitRender(unit,flags,ts,0,n,io);
 if(err||io->mNumberBuffers!=2)return err;
 auto index=frames.load(std::memory_order_relaxed);
 auto l=(float*)io->mBuffers[0].mData,r=(float*)io->mBuffers[1].mData;
 if(!l||!r)return noErr;
 for(UInt32 i=0;i<n;i++){
  size_t j=((index+i)*2)%ring.size();
  ring[j]=l[i];ring[j+1]=r[i];
 }
 frames.store(index+n,std::memory_order_release);return noErr;
}
static void connectAudio(){
 if(!desktop)require(desc.componentType==kAudioUnitType_MusicDevice,@"Live playback currently requires an instrument");
 AudioComponentDescription outDesc={kAudioUnitType_Output,kAudioUnitSubType_DefaultOutput,kAudioUnitManufacturer_Apple,0,0};
 auto component=AudioComponentFindNext(NULL,&outDesc);
 require(component,@"Default audio output unavailable");check(AudioComponentInstanceNew(component,&output),@"Output");
 AudioStreamBasicDescription fmt={};UInt32 sz=sizeof(fmt);
 check(AudioUnitGetProperty(output,kAudioUnitProperty_StreamFormat,2,0,&fmt,&sz),@"Hardware format");
 rate=fmt.mSampleRate;require(rate>=8000&&rate<=192000,@"Unsupported sample rate");
 ring.resize(size_t(rate)*60);
 fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
 check(AudioUnitSetProperty(output,kAudioUnitProperty_StreamFormat,1,0,&fmt,sizeof(fmt)),@"Output format");
 AURenderCallbackStruct cb={render,NULL};
 check(AudioUnitSetProperty(output,kAudioUnitProperty_SetRenderCallback,1,0,&cb,sizeof(cb)),@"Output callback");
 check(AudioUnitInitialize(output),@"Output init");
}
static void connectMIDI(){
 if(MIDIClientCreate(CFSTR("Relay"),nullptr,nullptr,&midi))return;
 if(MIDIInputPortCreateWithProtocol(midi,CFSTR("Keyboard"),kMIDIProtocol_1_0,&inputPort,^(const MIDIEventList *events,void*){
  const MIDIEventPacket *p=&events->packet[0];
  static const int lengths[16]={1,1,1,2,2,4,1,1,2,2,2,3,3,4,4,4};
  for(UInt32 i=0;i<events->numPackets;i++,p=MIDIEventPacketNext(p)){
   for(UInt32 j=0;j<p->wordCount;){
    UInt32 w=p->words[j],type=w>>28;j+=lengths[type];
    if(type==2){
     ++midiReaders;
     if(desktop){if(auto box=midiTarget.load())box->push(w);}
     else MusicDeviceMIDIEvent(unit,(w>>16)&255,(w>>8)&127,w&127,0);
     --midiReaders;
    }
   }
  }
 }))return;
 for(ItemCount i=0;i<MIDIGetNumberOfSources();i++){
  auto src=MIDIGetSource(i);
  if(src&&!MIDIPortConnectSource(inputPort,src,nullptr))sources++;
 }
}
static bool quitting=false;
static NSWindow *editor(){
 UInt32 n=0;check(AudioUnitGetPropertyInfo(unit,kAudioUnitProperty_CocoaUI,0,0,&n,nullptr),@"Cocoa UI");
 require(n>=sizeof(AudioUnitCocoaViewInfo),@"No AU editor");
 std::vector<char> bytes(n);auto info=(AudioUnitCocoaViewInfo*)bytes.data();
 check(AudioUnitGetProperty(unit,kAudioUnitProperty_CocoaUI,0,0,info,&n),@"Editor info");
 NSBundle *bundle=[NSBundle bundleWithURL:(__bridge NSURL*)info->mCocoaAUViewBundleLocation];
 [bundle load];
 static id<AUCocoaUIBase> factory;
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
static NSString *local(NSString *name){return [root stringByAppendingPathComponent:name];}
static NSString *slot(NSString *name){
 require([name isKindOfClass:NSString.class]&&name.length&&name.length<=48&&[name rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location==NSNotFound,@"Use an alphanumeric slot");
 return local([NSString stringWithFormat:@"%@-%@-%@.plist",plugin,probing?@"offline":@"live",name]);
}
static NSMutableDictionary *edits;
static void save(NSString *name){
 auto state=snapshot();
 NSMutableDictionary *values=[NSMutableDictionary dictionary];
 for(NSString *key in edits)values[key]=@(get((UInt32)key.longLongValue));
 NSDictionary *doc=@{@"state":state,@"overrides":values,@"component":plugin};
 require([doc writeToFile:slot(name) atomically:YES],@"Snapshot save failed");
}
static void recall(NSString *name){
 auto state=[NSDictionary dictionaryWithContentsOfFile:slot(name)];
 require([state[@"component"] isEqual:plugin],@"Missing or incompatible snapshot");
 restore(state[@"state"]);
 edits=[state[@"overrides"] mutableCopy];
 for(NSString *key in edits)setParam((UInt32)key.longLongValue,[edits[key] floatValue]);
}
static id capture(double seconds){
 require(output&&seconds>0&&seconds<=28,@"Live capture accepts 0–28 seconds");
 auto end=frames.load(std::memory_order_acquire);
 size_t count=std::min(end,(uint64_t)(seconds*rate));require(count>0,@"Empty buffer");
 NSMutableData *data=[NSMutableData dataWithLength:count*8];
 // Read completed frames with two seconds of headroom before wraparound.
 size_t start=((end-count)*2)%ring.size(),first=std::min(count*2,ring.size()-start);
 memcpy(data.mutableBytes,ring.data()+start,first*4);
 memcpy((float*)data.mutableBytes+first,ring.data(),(count*2-first)*4);
 require(frames.load()-end<rate,@"Capture overrun");
 NSString *path=local(@"recent.wav");
 NSURL *url=[NSURL fileURLWithPath:path];
 AudioStreamBasicDescription fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,8,1,8,2,32,0};
 AudioFileID f=nullptr;
 check(AudioFileCreateWithURL((__bridge CFURLRef)url,kAudioFileWAVEType,&fmt,kAudioFileFlags_EraseFile,&f),@"Create WAV");
 UInt32 n=(UInt32)data.length;auto err=AudioFileWriteBytes(f,false,0,&n,data.bytes);AudioFileClose(f);check(err,@"Write WAV");
 require(n==data.length,@"Short WAV");return @{@"file":path,@"frames":@(count)};
}
static id command(NSDictionary *q){
 NSString *op=q[@"op"];UInt32 i=[q[@"id"] unsignedIntValue];
 if([op isEqual:@"status"])return @{@"plugin":plugin,@"parameters":@(params.count),@"audio":@(output!=nullptr),@"rate":@(rate),@"frames":@(frames.load()),@"midiSources":@(sources),@"pid":@(getpid())};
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
static void serve(id (*handle)(NSDictionary*)){
 [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer){
  NSString *file=local(@"request.json");NSData *data=[NSData dataWithContentsOfFile:file];
  if(!data)return;
  [NSFileManager.defaultManager removeItemAtPath:file error:nil];
  NSDictionary *q=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if(![q isKindOfClass:NSDictionary.class])return;
  id result;
  @try{result=handle(q);}@catch(NSException *e){result=@{@"error":e.reason?:@"Failed"};}
  [json(@{@"key":q[@"key"]?:@"",@"result":result}) writeToFile:local(@"response.json") atomically:YES];

 }];
}
static void run(){
 if(!probing){[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];connectAudio();}
 initUnit();edits=[NSMutableDictionary dictionary];
 if([NSFileManager.defaultManager fileExistsAtPath:slot(@"last")])recall(@"last");
 if(!probing){editor();connectMIDI();check(AudioOutputUnitStart(output),@"Play");}
 print(command(@{@"op":@"status"}));
 serve(command);
 [NSApp finishLaunching];
 while(!quitting){@autoreleasepool{
  NSEvent *event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES];
  if(event)[NSApp sendEvent:event];
  [NSApp updateWindows];
 }}
 if(output)AudioOutputUnitStop(output);
 if(midi)MIDIClientDispose(midi);
 save(@"last");
}

#include "Desktop.mm"
