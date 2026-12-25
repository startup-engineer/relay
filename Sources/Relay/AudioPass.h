#pragma once
#include "MediaLimits.h"
#include "AudioWriter.h"
#include <array>
#include <atomic>
#include <memory>

// Session-only routes. An external source always records pre-inserts.
// Resampling taps the completed mix and cannot monitor itself.
enum class AudioFeed : unsigned { Midi, Stereo, Left, Right, Master };
enum class Listen : unsigned { Auto, In, Off };
struct AudioRoute {
 AudioFeed feed=AudioFeed::Midi;
 Listen monitor=Listen::Auto;
 bool external()const{return feed!=AudioFeed::Midi&&feed!=AudioFeed::Master;}
 bool listens(bool armed)const{return external()&&(monitor==Listen::In||(monitor==Listen::Auto&&armed));}
};
struct InputPair {
 const float *left=nullptr,*right=nullptr;
 InputPair select(AudioFeed feed)const noexcept{
  if(feed==AudioFeed::Left)return {left,left};
  if(feed==AudioFeed::Right)return {right,right};
  return *this;
 }
};

// One stream per distinct feed, independent of the number of armed lanes.
// Ownership stays on the control thread. The callback borrows the pass only
// while published, including the short tail needed for input compensation.
struct AudioPass {
 struct Stream {
  AudioWriter writer;
  AudioFeed feed;
  unsigned skip=0;
 };
 std::array<Stream,4> streams;
 unsigned count=0;
 uint64_t limit=0,start=0,loopStart=0,loopEnd=0;
 std::atomic<uint64_t> length{0};
 std::atomic<bool> failed{false},drained{false};
 bool stopping=false;
 unsigned lag=0;
 bool startStream(AudioFeed feed,const char *path,unsigned hz){
  if(count>=streams.size()||feed==AudioFeed::Midi)return false;
  auto &s=streams[count];
  if(!s.writer.start(path,hz))return false;
  s.feed=feed;
  ++count;
  limit=uint64_t(hz)*MediaLimits::arrangementSeconds;
  return true;
 }
 void render(const Transport::Plan &plan,unsigned n,InputPair input,unsigned latency,InputPair mix)noexcept{
  if(failed.load(std::memory_order_relaxed)||drained.load(std::memory_order_relaxed))return;
  const auto previous=length.load(std::memory_order_relaxed);
  if(!previous){
   if(stopping){drained=true;return;}
   start=plan.block.start;
   if(!loopEnd){
    if(start>=limit){failed=true;return;}
    limit-=start;
   }
   lag=latency;
   for(unsigned i=0;i<count;i++)if(streams[i].feed!=AudioFeed::Master)streams[i].skip=lag;
  }
  if(!stopping&&(!plan.block.running||plan.start!=loopStart||plan.end!=loopEnd)){
   failed=true;return;
  }
  const auto total=stopping?previous:std::min(limit,previous+n);
  bool complete=true;
  for(unsigned i=0;i<count;i++){
   auto &s=streams[i];
   auto pair=s.feed==AudioFeed::Master?mix:input.select(s.feed);
   if(!pair.left||!pair.right||s.writer.failed()){failed=true;return;}
   unsigned offset=std::min(n,s.skip);
   s.skip-=offset;
   unsigned frames=unsigned(std::min<uint64_t>(n-offset,total-s.writer.frames()));
   if(frames&&!s.writer.push(pair.left+offset,pair.right+offset,frames)){failed=true;return;}
   complete&=s.writer.frames()==total;
  }
  length=total;
  if((stopping||total==limit)&&complete)drained=true;
 }
 bool finish(){
  bool ok=!failed&&length&&drained;
  for(unsigned i=0;i<count;i++)if(!streams[i].writer.finish())ok=false;
  return ok;
 }
 void cancel(){
  for(unsigned i=0;i<count;i++)streams[i].writer.cancel();
 }
};
