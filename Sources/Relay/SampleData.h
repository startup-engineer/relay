#pragma once
#include "MediaLimits.h"
#include "StreamWaveform.h"
#include <atomic>
#include <vector>

// Owned by a loader until the main thread transfers the buffers to a track.
struct SampleData {
 std::vector<float> pcm;
 Waveform waveform;
 std::shared_ptr<StreamWaveform> streamWave;
 unsigned frames()const{return streamWave?streamWave->frames():unsigned(pcm.size()/2);}

 // Return the next stereo frame. Decode guarantees at least one frame.
 size_t readLoop(uint64_t start,float *left,float *right,unsigned frames) const {
  const size_t length=pcm.size()/2;
  size_t pos=start%length;
  while(frames){
   size_t count=std::min<size_t>(frames,length-pos);
   for(size_t i=0;i<count;++i){
    left[i]=pcm[2*(pos+i)];
    right[i]=pcm[2*(pos+i)+1];
   }
   frames-=count;left+=count;right+=count;pos+=count;
   if(pos==length)pos=0;
  }
  return pos;
 }
};
// A region-only audio lane has no primary PCM. All recorded regions own
// explicit source references. This identifier is never opened as a path.
static NSString *const audioLaneSource=@"relay:audio";
using SampleBatch=std::vector<SampleData>;

static SampleData decodeSample(NSString *path,double sampleRate){
 SampleData v;
 ExtAudioFileRef file=nullptr;
 check(ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],&file),@"Open sample");
 @try{
  AudioStreamBasicDescription fmt={sampleRate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,8,1,8,2,32,0};
  check(ExtAudioFileSetProperty(file,kExtAudioFileProperty_ClientDataFormat,sizeof(fmt),&fmt),@"Sample format");
  SInt64 length=0;
  UInt32 size=sizeof(length);
  if(!ExtAudioFileGetProperty(file,kExtAudioFileProperty_FileLengthFrames,&size,&length)
     &&length>0&&length<=sampleRate*MediaLimits::samplerSeconds)v.pcm.reserve(2*length);
  for(;;){
   UInt32 n=4096;float buf[8192];AudioBufferList data={1,{{2,sizeof(buf),buf}}};
   check(ExtAudioFileRead(file,&n,&data),@"Read sample");
   if(!n)break;
   require(v.pcm.size()+2*n<=sampleRate*2*MediaLimits::samplerSeconds,@"Use an audio track for files over two minutes");
   v.pcm.insert(v.pcm.end(),buf,buf+2*n);
  }
  require(!v.pcm.empty(),@"Empty sample");
  v.waveform.build(v.pcm);
  return v;
 }@finally{ExtAudioFileDispose(file);}
}

inline SampleBatch loadSamples(NSArray<NSDictionary *> *tracks,double sampleRate){
 SampleBatch samples(tracks.count);
 // Limit simultaneous file opens and decoders. Each worker writes to
 // disjoint preallocated slots, preserving project order on success or error.
 const size_t workers=std::min<size_t>(4,tracks.count);
 if(!workers)return samples;
 std::vector<NSString *> errors(tracks.count);
 auto slots=samples.data();
 auto failures=errors.data();
 // Let idle workers claim the next slot even when long clips cluster.
 std::atomic<size_t> next{0};
 auto cursor=&next;
 dispatch_apply(workers,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t){
  @autoreleasepool{
   for(;;){
    const size_t i=cursor->fetch_add(1,std::memory_order_relaxed);
    if(i>=tracks.count)break;
    NSDictionary *track=tracks[i];
    if(![track[@"kind"] isEqual:@"sample"]||[track[@"source"] isEqual:audioLaneSource])continue;
    @try{slots[i]=decodeSample(track[@"source"],sampleRate);}
    @catch(NSException *e){failures[i]=e.reason?:@"Could not decode sample";break;}
   }
  }
 });
 for(NSString *error:errors)if(error)require(false,error);
 return samples;
}
