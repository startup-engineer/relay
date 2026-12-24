#pragma once
#include <array>
#include <vector>

// Owned by a loader until the main thread transfers the buffers to a track.
struct SampleData {
 std::vector<float> pcm;
 std::array<float,872> waveform{};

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
     &&length>0&&length<=sampleRate*120)v.pcm.reserve(2*length);
  for(;;){
   UInt32 n=4096;float buf[8192];AudioBufferList data={1,{{2,sizeof(buf),buf}}};
   check(ExtAudioFileRead(file,&n,&data),@"Read sample");
   if(!n)break;
   require(v.pcm.size()+2*n<=sampleRate*240,@"Choose a sample under two minutes");
   v.pcm.insert(v.pcm.end(),buf,buf+2*n);
  }
  require(!v.pcm.empty(),@"Empty sample");
  for(size_t i=0;i<v.waveform.size();i++){
   size_t start=i*v.pcm.size()/v.waveform.size(),end=(i+1)*v.pcm.size()/v.waveform.size();
   for(size_t j=start;j<end;j++)v.waveform[i]=std::max(v.waveform[i],fabsf(v.pcm[j]));
  }
  return v;
 }@finally{ExtAudioFileDispose(file);}
}

static SampleBatch loadSamples(NSArray<NSDictionary *> *tracks,double sampleRate){
 SampleBatch samples(tracks.count);
 for(NSUInteger i=0;i<tracks.count;i++){
  NSDictionary *track=tracks[i];
  if([track[@"kind"] isEqual:@"sample"])
   samples[i]=decodeSample(track[@"source"],sampleRate);
 }
 return samples;
}
