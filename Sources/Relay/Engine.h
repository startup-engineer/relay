#import "Project.h"
#include <memory>
#include <unistd.h>

// Fixed capacity, published after setup. No file access, ARC or allocation in mixTracks.
constexpr unsigned blockLimit=8192;
struct Voice {
 AudioUnit au=nullptr;
 AudioComponentDescription component{};
 NSArray *catalogue=nil;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 NSWindow *window=nil;
 MidiInbox inbox;
 MixChannel mix;
 std::vector<float> pcm;
 std::atomic<bool> playing{false};
 std::atomic<uint64_t> position{0};
 std::atomic<int> error{0};
 ~Voice(){
  [window orderOut:nil];window.contentView=nil;
  if(au){AudioUnitUninitialize(au);AudioComponentInstanceDispose(au);}
 }
};
static RelayProject *project;
static std::unique_ptr<Voice> voices[32];
static std::atomic<unsigned> published{0};
static float scratch[2][blockLimit];
static std::atomic<float> masterPeak{0};
static OSStatus mixTracks(AudioUnitRenderActionFlags*,const AudioTimeStamp *ts,UInt32 n,AudioBufferList *io){
 if(n>blockLimit||io->mNumberBuffers!=2)return kAudioUnitErr_TooManyFramesToProcess;
 float *left=(float*)io->mBuffers[0].mData,*right=(float*)io->mBuffers[1].mData;
 if(!left||!right)return kAudio_ParamError;
 std::fill_n(left,n,0);std::fill_n(right,n,0);
 unsigned count=published.load();bool solo=false;
 for(unsigned i=0;i<count;i++)solo|=voices[i]->mix.solo.load();
 for(unsigned i=0;i<count;i++){
  Voice &v=*voices[i];
  float *a=scratch[0],*b=scratch[1];
  if(v.au){
   v.inbox.drain([&](unsigned s,unsigned d,unsigned value){
    return MusicDeviceMIDIEvent(v.au,s,d,value,0);
   });
   struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,n*4,a},{1,n*4,b}}};
   AudioUnitRenderActionFlags f=0;
   OSStatus e=AudioUnitRender(v.au,&f,ts,0,n,(AudioBufferList*)&buf);
   v.error=e;
   if(e||(f&kAudioUnitRenderAction_OutputIsSilence)){v.mix.peak=0;continue;}
   a=(float*)buf.ch[0].mData;b=(float*)buf.ch[1].mData;
   if(!a||!b)continue;
  }else if(v.playing.load()&&!v.pcm.empty()){
   auto pos=v.position.load();
   for(unsigned j=0;j<n;j++){
    a[j]=v.pcm[pos++];b[j]=v.pcm[pos++];
    if(pos==v.pcm.size())pos=0;
   }
   v.position=pos;
  }else{v.mix.peak=0;continue;}
  v.mix.sum(a,b,left,right,n,solo);
 }
 float high=0;
 for(unsigned j=0;j<n;j++){
  high=std::max({high,std::abs(left[j]),std::abs(right[j])});
  left[j]=std::clamp(left[j],-1.f,1.f);right[j]=std::clamp(right[j],-1.f,1.f);
 }
 masterPeak=high;return noErr;
}
static void decode(Voice &v,NSString *path){
 ExtAudioFileRef file=nullptr;
 check(ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],&file),@"Open sample");
 @try{
  AudioStreamBasicDescription fmt={rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,8,1,8,2,32,0};
  check(ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,sizeof(fmt),&fmt),@"Sample format");
  for(;;){
   UInt32 n=4096;float buf[8192];AudioBufferList data={1,{{2,sizeof(buf),buf}}};
   check(ExtAudioFileRead(file,&n,&data),@"Read sample");
   if(!n)break;
   require(v.pcm.size()+2*n<=rate*240,@"Choose a sample under two minutes");
   v.pcm.insert(v.pcm.end(),buf,buf+2*n);
  }
  require(!v.pcm.empty(),@"Empty sample");
 }@finally{ExtAudioFileDispose(file);}
}
static NSInteger selected(){
 return [[project.tracks valueForKey:@"id"] indexOfObject:project.selected];
}
static void focusTrack(){
 NSInteger i=selected();
 Voice *v=i==NSNotFound?nullptr:voices[i].get();
 unit=v?v->au:nullptr;params=v?v->catalogue:nil;edits=v?v->changes:nil;
 plugin=unit?project.tracks[i][@"source"]:@"";
 desc=v?v->component:AudioComponentDescription{};
 MidiInbox *next=unit?&v->inbox:nullptr;
 if(midiTarget.load()!=next){
  auto old=midiTarget.exchange(nullptr);while(midiReaders.load())usleep(100);
  if(old)old->panic=true;
  midiTarget=next;
 }
}
static void syncMix(Voice &v,NSDictionary *t){
 v.mix.gain=[t[@"gain"] floatValue];v.mix.pan=[t[@"pan"] floatValue];
 v.mix.mute=[t[@"mute"] boolValue];v.mix.solo=[t[@"solo"] boolValue];
}
static std::unique_ptr<Voice> prepareVoice(NSDictionary *t){
 auto v=std::make_unique<Voice>();syncMix(*v,t);
 if([t[@"kind"] isEqual:@"sample"])decode(*v,t[@"source"]);
 else{
  @try{
   unit=nullptr;load(t[@"source"]);v->au=unit;v->component=desc;
   require(desc.componentType==kAudioUnitType_MusicDevice,@"Choose an AU instrument");
   initUnit();v->catalogue=params;
   if(t[@"state"])restore(t[@"state"]);
   for(NSString *key in t[@"overrides"]){
    setParam(key.intValue,[t[@"overrides"][key] floatValue]);v->changes[key]=@YES;
   }
  }@finally{focusTrack();}
 }
 return v;
}
static void addTrack(NSString *source,NSString *kind){
 require(project.tracks.count<32,@"Maximum 32 tracks");
 RelayProject *temp=[RelayProject new];
 auto t=[temp add:source kind:kind];
 auto v=prepareVoice(t);
 unsigned i=published;voices[i]=std::move(v);
 [project.tracks addObject:t];project.selected=t[@"id"];published=i+1;focusTrack();
}
static void saveProject(NSString *path){
 @try{
  for(unsigned i=0;i<published;i++){
   Voice &v=*voices[i];if(!v.au)continue;
   unit=v.au;
   auto t=project.tracks[i];t[@"state"]=snapshot();
   NSMutableDictionary *values=[NSMutableDictionary dictionary];
   for(NSString *k in v.changes)values[k]=@(get(k.intValue));
   t[@"overrides"]=values;
  }
  NSError *err=nil;
  NSData *data=[NSPropertyListSerialization dataWithPropertyList:project.document format:NSPropertyListBinaryFormat_v1_0 options:0 error:&err];
  require(data&&[data writeToFile:path options:NSDataWritingAtomic error:&err],err.localizedDescription?:@"Save failed");
 }@finally{focusTrack();}
}
static void replaceProject(RelayProject *next){
 require(next!=nil,@"Invalid project");
 std::unique_ptr<Voice> staged[32];
 for(unsigned i=0;i<next.tracks.count;i++)staged[i]=prepareVoice(next.tracks[i]);
 if(output)check(AudioOutputUnitStop(output),@"Stop playback");
 midiTarget=nullptr;while(midiReaders.load())usleep(100);
 published=0;
 for(int i=0;i<32;i++)voices[i]=std::move(staged[i]);
 project=next;published=next.tracks.count;focusTrack();frames=0;
 if(output)check(AudioOutputUnitStart(output),@"Restart playback");
}
