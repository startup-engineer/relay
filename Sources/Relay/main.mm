#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <CoreMIDI/CoreMIDI.h>
#include <dlfcn.h>
#include <vector>
#include <atomic>
#include <cmath>

static AudioUnit output;

// Direct AUv2 calls are limited to isolated, offline probes with no editor.
static bool probing;

static NSString *root;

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
static void run();
static int desktopMain();
static NSString *sessionName=@"default";
static bool headless=false;
static bool namedSession(){return ![sessionName isEqual:@"default"];}
static NSDictionary *instanceInfo(){
 return @{@"name":sessionName,@"mode":headless?@"headless":@"desktop",@"pid":@(getpid())};
}
static bool desktop,quitting;
static NSString *local(NSString *);
static id capture(double);
#include "Capture.h"
#include "RenderStats.h"
#include "RenderAccess.h"
#include "DesktopStats.h"
static thread_local DesktopStats uiStats;
static RenderAccess renderAccess;
static RenderStats renderStats;
static CaptureRing ring;
static auto &frames=ring.frames;
static std::atomic<unsigned> midiSourceCount{0};
static std::atomic<bool> midiActivity{false};
#include "Instrument.h"
static Instrument standalone;
#include "MidiSources.h"
#include <mach/mach_time.h>
static MidiRouter input;
static MidiEndpoint standalonePort(1);
static MidiClock midiClock;
static MidiBlock liveBlock(const AudioTimeStamp *ts,UInt32 n){
 const auto host=ts&&(ts->mFlags&kAudioTimeStampHostTimeValid)?ts->mHostTime:0;
 return midiClock.block(host,mach_absolute_time(),n);
}
static OSStatus mixTracks(AudioUnitRenderActionFlags*,const AudioTimeStamp*,UInt32,AudioBufferList*);
int main(int argc,char **argv){@autoreleasepool{
 @try{
 if(argc<2||!strncmp(argv[1],"-psn",4)||(argc==2&&!strcmp(argv[1],"--desktop")))return desktopMain();
 if(!strcmp(argv[1],"--desktop")||!strcmp(argv[1],"--headless")){
  require(argc==4&&!strcmp(argv[2],"--session"),@"Expected --session NAME");
  sessionName=@(argv[3]);
  require(sessionName&&namedSession()&&sessionName.length&&
          NSEqualRanges([sessionName rangeOfString:@"^[a-z][a-z0-9-]{0,47}$" options:NSRegularExpressionSearch],
                        NSMakeRange(0,sessionName.length)),@"Invalid session name");
  headless=!strcmp(argv[1],"--headless");
  return desktopMain();
 }
 require(argc>=3,@"Usage: relay probe|open COMPONENT");
 probing=!strcmp(argv[1],"probe")||!strcmp(argv[1],"offline");[NSApplication sharedApplication];standalone.load(@(argv[2]));
 if(!strcmp(argv[1],"probe")){standalone.initUnit();print(standalone.probe());}
 else if((probing||!strcmp(argv[1],"open"))&&argc==4){root=@(argv[3]);run();}
 else require(false,@"Invalid command");
 }@catch(NSException *e){print(@{@"error":e.reason?:@"Failed"});_Exit(1);}
 _Exit(0);
}}

// Local control runs on the main run loop. The render callback only copies samples.

static OSStatus renderBlock(AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 if(!desktop)input.render(liveBlock(ts,n),1,[](unsigned) -> MidiEndpoint& {return standalonePort;},
  [](unsigned,unsigned s,unsigned d,unsigned v,unsigned offset){
   return MusicDeviceMIDIEvent(standalone.unit,s,d,v,offset);
  });
 OSStatus err=desktop?mixTracks(flags,ts,n,io):AudioUnitRender(standalone.unit,flags,ts,0,n,io);
 if(err||io->mNumberBuffers!=2)return err;

 auto l=(float*)io->mBuffers[0].mData,r=(float*)io->mBuffers[1].mData;
 if(!l||!r)return noErr;
 ring.append(l,r,n);return noErr;
}
static OSStatus render(void*,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,UInt32,UInt32 n,AudioBufferList *io){
 auto start=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
 RenderAccess::Claim claim(renderAccess);
 if(!claim){
  // The main thread owns the project and capture ring for this boundary.
  for(UInt32 i=0;i<io->mNumberBuffers;i++){
   auto &b=io->mBuffers[i];
   if(b.mData)memset(b.mData,0,std::min<size_t>(b.mDataByteSize,n*sizeof(float)));
  }
  if(flags)*flags|=kAudioUnitRenderAction_OutputIsSilence;
  return noErr;
 }
 auto result=renderBlock(flags,ts,n,io);
 renderStats.record(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-start,n,rate,result!=noErr);
 return result;
}
static void prepareAudio(AudioUnit &unit,double &sampleRate){
 if(!desktop)require(standalone.desc.componentType==kAudioUnitType_MusicDevice,@"Live playback currently requires an instrument");
 AudioComponentDescription outDesc={kAudioUnitType_Output,kAudioUnitSubType_DefaultOutput,kAudioUnitManufacturer_Apple,0,0};
 auto component=AudioComponentFindNext(NULL,&outDesc);
 require(component,@"Default audio output unavailable");check(AudioComponentInstanceNew(component,&unit),@"Output");
 AudioStreamBasicDescription fmt={};UInt32 sz=sizeof(fmt);
 check(AudioUnitGetProperty(unit,kAudioUnitProperty_StreamFormat,2,0,&fmt,&sz),@"Hardware format");
 sampleRate=fmt.mSampleRate;require(sampleRate>=8000&&sampleRate<=192000,@"Unsupported sample rate");
 ring.configure(size_t(sampleRate)*30);
 fmt={sampleRate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,2,32,0};
 check(AudioUnitSetProperty(unit,kAudioUnitProperty_StreamFormat,1,0,&fmt,sizeof(fmt)),@"Output format");
 AURenderCallbackStruct cb={render,NULL};
 check(AudioUnitSetProperty(unit,kAudioUnitProperty_SetRenderCallback,1,0,&cb,sizeof(cb)),@"Output callback");
 check(AudioUnitInitialize(unit),@"Output init");
}
static void setDeviceRate(double sampleRate){
 rate=sampleRate;
 mach_timebase_info_data_t timebase{};mach_timebase_info(&timebase);
 midiClock.framesPerTick=rate*1e-9*timebase.numer/timebase.denom;
}
// Create the client on AppKit's running event loop. A transient worker can
// enumerate at startup yet never see later device changes. The serial queue
// owns port setup, source enumeration and reconciliation.
static dispatch_queue_t midiQueue=dispatch_queue_create("local.reet.Relay.midi",DISPATCH_QUEUE_SERIAL);
static MIDIClientRef midi;
static MIDIPortRef inputPort;
static MidiSources connected;
static bool closingMIDI;

static void refreshMIDI(MIDIEndpointRef removed=0){
 if(!inputPort)return;
 std::vector<MIDIEndpointRef> online;
 auto count=MIDIGetNumberOfSources();
 for(ItemCount i=0;i<count;++i){
  auto src=MIDIGetSource(i);
  SInt32 offline=0;
  if(!src)continue;
  if(!MIDIObjectGetIntegerProperty(src,kMIDIPropertyOffline,&offline)&&offline)continue;
  online.push_back(src);
 }
 midiSourceCount=connected.reconcile(input,online,removed,
  [](MIDIEndpointRef src,uint32_t token){
   return !MIDIPortConnectSource(inputPort,src,reinterpret_cast<void*>(uintptr_t(token)+1));
  },[](MIDIEndpointRef src){MIDIPortDisconnectSource(inputPort,src);});
}

static void connectMIDI(){
 if(!desktop)input.selected=standalonePort.id;
 if(closingMIDI||midi)return;
 if(MIDIClientCreateWithBlock(CFSTR("Relay"),&midi,^(const MIDINotification *message){
  MIDIEndpointRef removed=0;
  switch(message->messageID){
   case kMIDIMsgObjectRemoved:{
    auto change=reinterpret_cast<const MIDIObjectAddRemoveNotification*>(message);
    if(change->childType==kMIDIObjectType_Source)removed=change->child;
    break;
   }
   case kMIDIMsgPropertyChanged:{
    auto change=reinterpret_cast<const MIDIObjectPropertyChangeNotification*>(message);
    if(!CFEqual(change->propertyName,kMIDIPropertyOffline))return;
    break;
   }
   case kMIDIMsgObjectAdded:
   case kMIDIMsgSetupChanged:break;
   default:return;
  }
  dispatch_async(midiQueue,^{refreshMIDI(removed);});
 }))return;
 dispatch_async(midiQueue,^{
  if(MIDIInputPortCreateWithProtocol(midi,CFSTR("Keyboard"),kMIDIProtocol_1_0,&inputPort,^(const MIDIEventList *events,void *source){
   const MIDIEventPacket *p=&events->packet[0];
   static const int lengths[16]={1,1,1,2,2,4,1,1,2,2,2,3,3,4,4,4};
   for(UInt32 i=0;i<events->numPackets;i++,p=MIDIEventPacketNext(p)){
    for(UInt32 j=0;j<p->wordCount;){
     UInt32 w=p->words[j],type=w>>28;j+=lengths[type];
     if(type==2){
      midiActivity.store(true,std::memory_order_relaxed);
      input.receive(w,p->timeStamp?p->timeStamp:mach_absolute_time(),uint32_t(uintptr_t(source)-1));
     }
    }
   }
  }))return;
  refreshMIDI();
 });
}
static void disconnectMIDI(){
 closingMIDI=true;
 dispatch_sync(midiQueue,^{
  inputPort=0;
  if(midi){MIDIClientDispose(midi);midi=0;}
  midiSourceCount=0;
 });
}

static NSString *local(NSString *name){return [root stringByAppendingPathComponent:name];}
static id capture(double seconds){
 require(output&&seconds>0&&seconds<=28,@"Live capture accepts 0–28 seconds");
 auto end=frames.load(std::memory_order_acquire);
 size_t count=std::min(end,(uint64_t)(seconds*rate));require(count>0,@"Empty buffer");
 NSMutableData *data=[NSMutableData dataWithLength:count*8];
 require(ring.read(end,count,(float*)data.mutableBytes),@"Capture overrun");
 NSString *path=local(@"recent.wav");
 NSURL *url=[NSURL fileURLWithPath:path];
 AudioStreamBasicDescription fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,8,1,8,2,32,0};
 AudioFileID f=nullptr;
 check(AudioFileCreateWithURL((__bridge CFURLRef)url,kAudioFileWAVEType,&fmt,kAudioFileFlags_EraseFile,&f),@"Create WAV");
 UInt32 n=(UInt32)data.length;auto err=AudioFileWriteBytes(f,false,0,&n,data.bytes);AudioFileClose(f);check(err,@"Write WAV");
 require(n==data.length,@"Short WAV");return @{@"file":path,@"frames":@(count)};
}
static void processRequest(id (*handle)(NSDictionary*)){
 NSString *file=local(@"request.json");
 NSData *data=[NSData dataWithContentsOfFile:file];
 if(!data||![NSFileManager.defaultManager removeItemAtPath:file error:nil])return;
 NSDictionary *q=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
 NSString *key=@"";
 NSData *reply;
 @try{
  require([q isKindOfClass:NSDictionary.class],@"Expected a JSON object");
  if([q[@"key"] isKindOfClass:NSString.class])key=q[@"key"];
  require([q[@"op"] isKindOfClass:NSString.class],@"Missing op");
  reply=json(@{@"key":key,@"result":handle(q)});
 }@catch(NSException *e){
  reply=json(@{@"key":key,@"result":@{@"error":e.reason?:@"Failed",@"code":@"request_failed"}});
 }
 [reply writeToFile:local(@"response.json") atomically:YES];
}
static void serve(id (*handle)(NSDictionary*)){
 [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer){
  processRequest(handle);
 }];
}
static void run(){
 if(!probing){[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];prepareAudio(output,rate);setDeviceRate(rate);}
 standalone.initUnit();
 if([NSFileManager.defaultManager fileExistsAtPath:standalone.slot(@"last")])standalone.recall(@"last");
 static NSWindow *standaloneWindow;
 if(!probing){standaloneWindow=standalone.editor();require(standaloneWindow!=nil,@"Missing editor");connectMIDI();check(AudioOutputUnitStart(output),@"Play");}
 print(standalone.command(@{@"op":@"status"}));
 serve([](NSDictionary *q){return standalone.command(q);});
 [NSApp finishLaunching];
 while(!quitting){@autoreleasepool{
  NSEvent *event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES];
  if(event)[NSApp sendEvent:event];
  [NSApp updateWindows];
 }}
 if(output)AudioOutputUnitStop(output);
 disconnectMIDI();
 standalone.save(@"last");
}

#include "Desktop.mm"
