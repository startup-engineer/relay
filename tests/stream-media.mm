// Standalone: xcrun clang++ -std=c++17 -O2 -fobjc-arc -Wall -framework Foundation -framework AudioToolbox tests/stream-media.mm -o /tmp/relay-stream-media-test && /tmp/relay-stream-media-test
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <cassert>
static void require(bool ok,NSString *why){
 if(!ok)[NSException raise:@"MediaTest" format:@"%@",why];
}
static void check(OSStatus status,NSString *step){
 if(status)[NSException raise:@"MediaTest" format:@"%@ failed (%d)",step,(int)status];
}
#include "../Sources/Relay/SampleData.h"
#include "../Sources/Relay/StreamMedia.h"

// A sparse fixture exercises 64-bit offsets without writing gigabytes.
static void writeWave(NSString *path,unsigned hz,uint64_t frames,bool reserved,bool large){
 const auto prefix=reserved?36:0;
 uint64_t offset=58+prefix,bytes=frames*8;
 char h[94]{};
 auto put=[&](int at,auto n){memcpy(h+at,&n,sizeof(n));};
 memcpy(h,large?"RF64":"RIFF",4);
 put(4,large?UINT32_MAX:uint32_t(bytes+offset-8));
 memcpy(h+8,"WAVE",4);
 if(reserved){
  memcpy(h+12,large?"ds64":"JUNK",4);
  put(16,28u);
  if(large){
   put(20,bytes+offset-8);
   put(28,bytes);
   put(36,frames);
  }
 }
 memcpy(h+prefix+12,"fmt ",4);
 put(prefix+16,18u);
 put(prefix+20,uint16_t(3));put(prefix+22,uint16_t(2));
 put(prefix+24,hz);put(prefix+28,hz*8);
 put(prefix+32,uint16_t(8));put(prefix+34,uint16_t(32));
 memcpy(h+prefix+38,"fact",4);put(prefix+42,4u);put(prefix+46,uint32_t(frames));
 memcpy(h+prefix+50,"data",4);put(prefix+54,large?UINT32_MAX:uint32_t(bytes));
 int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_TRUNC,0600);
 assert(fd>=0&&write(fd,h,offset)==ssize_t(offset));
 float impulse[]={.5f,-.25f};
 assert(pwrite(fd,impulse,8,offset+8000)==8);
 assert(pwrite(fd,impulse,8,offset+bytes-8)==8);
 close(fd);
}
static void verify(const StreamMedia &m,unsigned i){
 float pair[2];
 assert(pread(m.fd,pair,8,m.offset+uint64_t(i)*8)==8&&pair[0]==.5f&&pair[1]==-.25f);
}
static void rejected(NSString *path){
 @try{StreamMedia::open(path,192000);assert(false);}
 @catch(NSException *e){assert([e.name isEqual:@"MediaTest"]);}
}

int main(){@autoreleasepool{
 auto dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 assert([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]);
 NSString *path=[dir stringByAppendingPathComponent:@"Test.wav"];
 @try{
  const unsigned hz=8000;
  writeWave(path,hz,hz*30,false,false);
  assert(!StreamMedia::open(path,hz));
  assert(decodeSample(path,hz).pcm.size()==hz*60);
  for(bool reserved:{false,true}){
   writeWave(path,hz,hz*121,reserved,false);
   auto m=StreamMedia::open(path,hz);
   assert(m->direct&&m->frames==hz*121&&m->offset==(reserved?94:58));
   verify(*m,1000);verify(*m,m->frames-1);
   assert(!truncate(path.fileSystemRepresentation,m->offset+uint64_t(m->frames)*8-1));
   rejected(path);
  }
  writeWave(path,192000,192000*3600,true,true);
  auto huge=StreamMedia::open(path,192000);
  assert(huge->direct&&huge->frames==192000*3600);
  verify(*huge,huge->frames-1);
  huge.reset();
  writeWave(path,192000,192000*3600+1,true,true);
  rejected(path);
  writeWave(path,hz,hz*31,true,true);
  auto converted=StreamMedia::open(path,16000);
  assert(!converted->direct&&converted->offset==0&&converted->frames==31*16000);
  struct stat info{};
  assert(!fstat(converted->fd,&info)&&!info.st_nlink&&info.st_size==converted->frames*8);
  float pair[2];
  assert(pread(converted->fd,pair,8,2000*8)==8&&pair[0]>.2f&&pair[1]<-.1f);

  // Mono PCM requires channel expansion through ExtAudioFile.
  AudioStreamBasicDescription fmt={hz,kAudioFormatLinearPCM,kAudioFormatFlagIsSignedInteger|kAudioFormatFlagIsPacked,2,1,2,1,16,0};
  AudioFileID file=nullptr;
  check(AudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],kAudioFileWAVEType,&fmt,kAudioFileFlags_EraseFile,&file),@"Create mono");
  std::vector<int16_t> mono(hz*121,8192);
  UInt32 n=mono.size()*2;
  check(AudioFileWriteBytes(file,false,0,&n,mono.data()),@"Write mono");
  check(AudioFileClose(file),@"Close mono");
  auto decoded=StreamMedia::open(path,hz);
  assert(!decoded->direct&&decoded->frames==hz*121);
  assert(pread(decoded->fd,pair,8,120*hz*8)==8&&pair[0]==.25f&&pair[1]==.25f);
  assert(!fstat(decoded->fd,&info)&&!info.st_nlink);
  puts("PASS: short resident, 121 s stereo direct and mono converted, truncated WAV, one-hour RF64, anonymous PCM and rate conversion");
 }@finally{[NSFileManager.defaultManager removeItemAtPath:dir error:nil];}
}}
