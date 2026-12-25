#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

// Eight-way reduction keeps the index below 4% of stereo float PCM for long files.
// Unaligned boundaries are read exactly, so a transient never bleeds across a cut.
class Waveform {
public:
 struct Range {
  float low=INFINITY,high=-INFINITY;
  void add(float x){low=std::min(low,x);high=std::max(high,x);}
 };
 using Pair=std::array<Range,2>;
private:
 static constexpr size_t block=64,fan=8;
 std::vector<std::vector<Pair>> levels;
 static void scan(Pair &dst,const std::vector<float> &pcm,size_t begin,size_t end){
  if(end-begin>=8){
   // Reduce four interleaved stereo frames independently to keep the
   // min/max accumulators in SIMD registers even with strict float math.
   Pair lanes[4];
   for(;begin+4<=end;begin+=4)
    for(unsigned j=0;j<4;++j)
     for(int c=0;c<2;++c)lanes[j][c].add(pcm[2*(begin+j)+c]);
   for(const auto &lane:lanes)merge(dst,lane);
  }
  for(size_t i=begin;i<end;++i)
   for(int c=0;c<2;++c)dst[c].add(pcm[2*i+c]);
 }
 static void merge(Pair &dst,const Pair &src){
  for(int c=0;c<2;c++){
   dst[c].low=std::min(dst[c].low,src[c].low);
   dst[c].high=std::max(dst[c].high,src[c].high);
  }
 }
public:
 size_t storageBytes()const{
  size_t bytes=levels.capacity()*sizeof(std::vector<Pair>);
  for(const auto &level:levels)bytes+=level.capacity()*sizeof(Pair);
  return bytes;
 }
 void build(const std::vector<float> &pcm){
  levels.clear();
  size_t count=pcm.size()/2/block;
  if(!count)return;
  levels.emplace_back(count);
  for(size_t i=0;i<count;i++){
   Pair peaks;
   scan(peaks,pcm,i*block,(i+1)*block);
   levels[0][i]=peaks;
  }
  while(count>=fan){
   count/=fan;
   levels.emplace_back(count);
   auto &prev=levels[levels.size()-2];
   for(size_t i=0;i<count*fan;i++)merge(levels.back()[i/fan],prev[i]);
  }
 }
 Pair query(const std::vector<float> &pcm,size_t begin,size_t end)const{
  Pair result;
  end=std::min(end,pcm.size()/2);
  if(begin>=end)return result;
  // Scan only the partial blocks at the edges. Keep alignment checks
  // out of the per-frame loop, especially for narrow pixel columns.
  size_t aligned=levels.empty()?end:std::min(end,((begin+block-1)/block)*block);
  scan(result,pcm,begin,aligned);
  begin=aligned;
  while(end-begin>=block){
   size_t size=block,level=0;
   while(level+1<levels.size()&&begin%(size*fan)==0&&size*fan<=end-begin){
    size*=fan;
    ++level;
   }
   merge(result,levels[level][begin/size]);
   begin+=size;
  }
  scan(result,pcm,begin,end);
  return result;
 }
};

// Half-open source frame range. Rendering and mouse gestures share this transform.
struct WaveView {
 unsigned start=0,count=1;
 double fraction(double frame)const{return (frame-start)/count;}
 double frame(double fraction)const{return start+fraction*count;}
 WaveView zoom(double anchor,double factor,unsigned total)const{
  anchor=std::clamp(anchor,0.,1.);
  unsigned n=unsigned(std::clamp(std::round(count*factor),double(std::min(16u,total)),double(total)));
  return {unsigned(std::clamp(std::round(frame(anchor)-anchor*n),0.,double(total-n))),n};
 }
};
