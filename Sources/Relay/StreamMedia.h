#pragma once
#include "MediaLimits.h"
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <memory>
#include <sys/stat.h>
#include <unistd.h>

// Worker-only preparation. Consumers duplicate fd and read the same frame
// layout regardless of the original codec, rate or container.
struct StreamMedia {
 int fd=-1;
 uint64_t offset=0;
 unsigned frames=0;
 bool direct=false;
 StreamMedia()=default;
 StreamMedia(const StreamMedia&)=delete;
 ~StreamMedia(){if(fd>=0)::close(fd);}

 static std::unique_ptr<StreamMedia> open(NSString *path,double rate){
  require(rate>=8000&&rate<=192000,@"Unsupported playback rate");
  auto media=std::make_unique<StreamMedia>();
  auto wave=media->inspect(path);
  if(wave.rate){
   if(!streamed(wave.frames,wave.rate))return nullptr;
   if(wave.rate==rate){
    media->direct=true;
    media->offset=wave.offset;
    media->frames=unsigned(wave.frames);
    return media;
   }
   media->resample(wave,rate);
  }else if(!media->decode(path,rate))return nullptr;
  require(media->frames,@"Empty audio stream");
  return media;
 }

 // Legacy stem imports also expose a playable sampler. Keep it for stems
 // that fit, and route longer files through an arrangement-only lane.
 static bool exceedsSampler(NSString *path){
  StreamMedia probe;
  auto wave=probe.inspect(path);
  if(wave.rate)return wave.frames>uint64_t(wave.rate)*MediaLimits::samplerSeconds;
  return probe.decode(path,0,Mode::InspectSampler);
 }

 void beginBacking(){temporary();}
 void append(const float *buffer,unsigned n){
   const char *p=reinterpret_cast<const char *>(buffer);
   size_t remaining=size_t(n)*8;
   while(remaining){
    auto k=write(fd,p,remaining);
    if(k<0&&errno==EINTR)continue;
    require(k>0,@"Write temporary audio backing. Check available disk space.");
    p+=k;remaining-=k;
   }
   frames+=n;
 }
 void readFrames(unsigned start,unsigned count,float *dst)const{
  require(start<=frames&&count<=frames-start&&readAt(fd,dst,size_t(count)*8,offset+uint64_t(start)*8),@"Read source for warp");
 }

private:
 struct Wave {uint64_t offset=0,frames=0;unsigned rate=0;};
 Wave inspect(NSString *path){
  fd=::open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK);
  require(fd>=0,@"Open audio source");
  struct stat info{};
  require(!fstat(fd,&info)&&S_ISREG(info.st_mode)&&info.st_size>0,@"Expected an audio file");
  return inspectWave(info.st_size);
 }
 static bool streamed(uint64_t count,double hz){
  require(hz>0&&std::isfinite(hz)&&count<=hz*MediaLimits::arrangementSeconds,@"Audio source exceeds one hour");
  return count>hz*MediaLimits::residentRegionSeconds;
 }
 static bool readAt(int file,void *buffer,size_t bytes,uint64_t at){
  auto dst=static_cast<char *>(buffer);
  while(bytes){
   auto n=pread(file,dst,bytes,at);
   if(n<0&&errno==EINTR)continue;
   if(n<=0)return false;
   at+=n;dst+=n;bytes-=n;
  }
  return true;
 }
 template<class T> T field(uint64_t pos)const{
  T value;
  require(readAt(fd,&value,sizeof(value),pos),@"Truncated WAVE header");
  return value; // WAVE and native macOS are little endian.
 }

 // Recognize only contiguous stereo IEEE float. Other formats use Core
 // Audio. A ds64 chunk supplies the actual sizes for RF64 recordings.
 Wave inspectWave(uint64_t size)const{
  char header[12];
  if(!readAt(fd,header,12,0)||memcmp(header+8,"WAVE",4))return {};
  bool large=!memcmp(header,"RF64",4);
  if(!large&&memcmp(header,"RIFF",4))return {};
  uint64_t dataSize=0,samples=0;
  if(large){
   char tag[4];
   require(size>=48&&field<uint32_t>(4)==UINT32_MAX&&readAt(fd,tag,4,12)&&!memcmp(tag,"ds64",4)&&
           field<uint32_t>(16)>=28&&field<uint64_t>(20)==size-8,@"Invalid RF64 header");
   dataSize=field<uint64_t>(28);
   samples=field<uint64_t>(36);
  }else{
   uint64_t declared=uint64_t(field<uint32_t>(4))+8;
   require(declared<=size,@"Truncated WAVE file");
   size=declared;
  }
  unsigned hz=0;
  for(uint64_t pos=12;pos+8<=size;){
   char tag[4];
   require(readAt(fd,tag,4,pos),@"Read WAVE chunk");
   uint64_t bytes=field<uint32_t>(pos+4);
   pos+=8;
   bool data=!memcmp(tag,"data",4);
   if(data&&large&&bytes==UINT32_MAX)bytes=dataSize;
   require(bytes<=size-pos,@"Truncated WAVE chunk");
   if(!memcmp(tag,"fmt ",4)){
    require(bytes>=16,@"Incomplete WAVE format");
    if(field<uint16_t>(pos)!=3||field<uint16_t>(pos+2)!=2||field<uint16_t>(pos+14)!=32)return {};
    hz=field<uint32_t>(pos+4);
    require(hz&&field<uint16_t>(pos+12)==8&&field<uint32_t>(pos+8)==uint64_t(hz)*8,@"Invalid float WAVE layout");
   }
   if(data){
    if(!hz)return {};
    require(bytes&&bytes%8==0&&(!large||(dataSize==bytes&&samples==bytes/8)),@"Invalid float WAVE length");
    return {pos,bytes/8,hz};
   }
   pos+=bytes+(bytes&1);
  }
  return {};
 }

 // mkstemp creates private storage. Unlink immediately so decoder errors,
 // cancellation and process exit all retire the backing automatically.
 void temporary(){
  NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:@"Relay-PCM-XXXXXX"];
  char name[PATH_MAX];
  require([path getFileSystemRepresentation:name maxLength:sizeof(name)],@"Invalid temporary path");
  fd=mkstemp(name);
  require(fd>=0,@"Create temporary audio backing");
  require(!unlink(name)&&!fcntl(fd,F_SETFD,FD_CLOEXEC),@"Secure temporary audio backing");
 }
 static AudioStreamBasicDescription format(double hz){
  return {hz,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,8,1,8,2,32,0};
 }
 template<class Next> void convert(double rate,Next next){
  temporary();
  for(;;){
   float buffer[8192];
   UInt32 n=4096;
   AudioBufferList output={1,{{2,sizeof(buffer),buffer}}};
   next(output,n);
   if(!n)break;
   require(n<=4096&&frames+n<=rate*MediaLimits::arrangementSeconds,@"Audio source exceeds one hour");
   append(buffer,n);
  }
 }
 enum class Mode { Prepare, InspectSampler };
 bool decode(NSString *path,double rate,Mode mode=Mode::Prepare){
  ::close(fd);fd=-1;
  ExtAudioFileRef file=nullptr;
  check(ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],&file),@"Open audio stream");
  @try{
   AudioStreamBasicDescription original{};
   UInt32 bytes=sizeof(original);
   check(ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileDataFormat,&bytes,&original),@"Read audio format");
   SInt64 length=0;
   bytes=sizeof(length);
   bool known=!ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileLengthFrames,&bytes,&length)&&length>0;
   if(mode==Mode::InspectSampler)return !known||length>original.mSampleRate*MediaLimits::samplerSeconds;
   if(known&&!streamed(length,original.mSampleRate))return false;
   auto client=format(rate);
   check(ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,sizeof(client),&client),@"Set audio format");
   convert(rate,[&](AudioBufferList &out,UInt32 &count){
    check(ExtAudioFileRead(file,&count,&out),@"Decode audio backing");
   });
   return true;
  }@finally{ExtAudioFileDispose(file);}
 }

 // Feed native PCM directly to the converter, including files whose data
 // exceeds RIFF's 32-bit size field. Keep both sides bounded by one block.
 struct Input {
  int file;
  Wave wave;
  float buffer[8192];
  ~Input(){::close(file);}
  static OSStatus supply(AudioConverterRef,UInt32 *count,AudioBufferList *data,
                         AudioStreamPacketDescription **,void *context){
   auto &in=*static_cast<Input *>(context);
   *count=UInt32(std::min<uint64_t>(std::min(*count,4096u),in.wave.frames));
   UInt32 bytes=*count*8;
   if(!readAt(in.file,in.buffer,bytes,in.wave.offset))return kAudioFileInvalidFileError;
   data->mNumberBuffers=1;
   data->mBuffers[0]={2,bytes,in.buffer};
   in.wave.offset+=bytes;in.wave.frames-=*count;
   return noErr;
  }
 };
 void resample(Wave wave,double rate){
  Input input{fd,wave,{}};
  fd=-1;
  AudioConverterRef converter=nullptr;
  auto src=format(wave.rate),dst=format(rate);
  check(AudioConverterNew(&src,&dst,&converter),@"Prepare audio rate conversion");
  @try{
   convert(rate,[&](AudioBufferList &out,UInt32 &count){
    check(AudioConverterFillComplexBuffer(converter,Input::supply,&input,&count,&out,nullptr),@"Convert audio rate");
   });
  }@finally{AudioConverterDispose(converter);}
 }
};
