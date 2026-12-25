#pragma once
#include "Waveform.h"
#include <atomic>
#include <cerrno>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <unistd.h>

// Independent of playback's read-ahead. A long zoom or a scrub cannot
// evict audio pages. The overview is immutable once the loader publishes it.
class StreamWaveform {
 using Pair=Waveform::Pair;
 static constexpr unsigned fan=8,maxBins=131072;
 unsigned stride=256;
 std::vector<std::vector<Pair>> levels;
 inline static std::atomic<uint64_t> revisionCounter{0};

 static void merge(Pair &out,const Pair &in){
  for(unsigned c=0;c<2;c++){
   out[c].add(in[c].low);
   out[c].add(in[c].high);
  }
 }
 struct File {
  int fd=-1;
  uint64_t offset=0;
  unsigned frames=0;
  ~File(){if(fd>=0)close(fd);}
  bool read(float *dst,unsigned frame,unsigned count)const{
   size_t bytes=size_t(count)*2*sizeof(float);
   off_t pos=offset+uint64_t(frame)*2*sizeof(float);
   auto *p=reinterpret_cast<char*>(dst);
   while(bytes){
    ssize_t n=pread(fd,p,bytes,pos);
    if(n<0&&errno==EINTR)continue;
    if(n<=0)return false;
    p+=n;pos+=n;bytes-=n;
   }
   return true;
  }
 };

public:
 // A settled zoom needs at most one min/max pair per device pixel.
 // At sample zoom there is a single value for each channel per frame.
 struct Detail {
  WaveView view;
  unsigned columns;
  std::vector<Pair> peaks;
  bool ready=false;
  bool fill(const File &file){
   peaks.resize(columns);
   const unsigned chunk=16384;
   std::vector<float> pcm(2*std::min(chunk,view.count));
   unsigned pixel=0;
   auto boundary=[&]{return unsigned(uint64_t(pixel+1)*view.count/columns);};
   unsigned next=boundary();
   float last[2]={};
   for(unsigned i=0;i<view.count;){
    unsigned n=std::min(view.count-i,chunk);
    if(!file.read(pcm.data(),view.start+i,n))return false;
    for(unsigned j=0;j<n;j++,i++){
     if(i==next){
      ++pixel;
      next=boundary();
      // Match the in-memory renderer's half-sample joins without ever
      // reading the clip's outside neighbours.
      if(columns<view.count)for(unsigned c=0;c<2;c++){
       float mid=(last[c]+pcm[j*2+c])*.5f;
       peaks[pixel-1][c].add(mid);
       peaks[pixel][c].add(mid);
      }
     }
     for(unsigned c=0;c<2;c++){
      last[c]=pcm[j*2+c];
      peaks[pixel][c].add(last[c]);
     }
    }
   }
   return true;
  }
 };

private:
 // The mutex protects only cache metadata. Neither file access nor peak
 // computation holds it. Render never touches the waveform cache.
 static constexpr unsigned maxPixels=32768;
 struct Cache {
  File file;
  std::mutex lock;
  std::vector<std::shared_ptr<Detail>> recent;
  unsigned pixels=0;
  bool failed=false;
  std::atomic<uint64_t> revision{0};
 };
 std::shared_ptr<Cache> cache=std::make_shared<Cache>();
 static dispatch_queue_t queue(){
  static auto q=dispatch_queue_create("local.reet.Relay.waveform",DISPATCH_QUEUE_SERIAL);
  return q;
 }

public:
 // Worker only, once per source. PCM is interleaved native stereo float.
 bool build(int fd,uint64_t offset,unsigned frames){
  if(!frames||cache->file.fd>=0||offset>INT64_MAX-uint64_t(frames)*8)return false;
  auto &file=cache->file;
  file.fd=fcntl(fd,F_DUPFD_CLOEXEC,0);
  if(file.fd<0)return false;
  file.offset=offset;file.frames=frames;
  while(uint64_t(stride)*maxBins<frames)stride*=2;
  levels.emplace_back((uint64_t(frames)+stride-1)/stride);
  constexpr unsigned chunk=65536;
  std::vector<float> pcm(2*std::min(frames,chunk));
  for(unsigned i=0;i<frames;){
   unsigned n=std::min(frames-i,chunk);
   if(!file.read(pcm.data(),i,n))return false;
   for(unsigned j=0;j<n;){
    Pair &bin=levels[0][(i+j)/stride];
    unsigned end=std::min(j+stride,n);
    for(;j<end;j++){
     bin[0].add(pcm[2*j]);
     bin[1].add(pcm[2*j+1]);
    }
   }
   i+=n;
  }
  while(levels.back().size()>=fan){
   levels.emplace_back(levels.back().size()/fan);
   auto &prev=levels[levels.size()-2];
   for(size_t i=0;i<levels.back().size()*fan;i++)merge(levels.back()[i/fan],prev[i]);
  }
  return true;
 }

 // Include intersecting bins so no transient disappears in an overview.
 Pair query(size_t begin,size_t end)const{
  Pair out;
  end=std::min(size_t(cache->file.frames),end);
  if(begin>=end)return out;
  begin/=stride;end=(end+stride-1)/stride;
  while(begin<end){
   size_t n=1,level=0;
   while(level+1<levels.size()&&begin%(n*fan)==0&&n*fan<=end-begin){n*=fan;++level;}
   merge(out,levels[level][begin/n]);
   begin+=n;
  }
  return out;
 }

 std::shared_ptr<const Detail> detail(WaveView view,unsigned pixels)const{
  unsigned columns=std::min(view.count,pixels);
  if(!columns||columns>maxPixels/2||size_t(view.start)+view.count>cache->file.frames||
     view.count>1048576||view.count>uint64_t(columns)*stride*2)return {};
  auto &c=*cache;
  std::lock_guard guard(c.lock);
  if(c.failed)return {};
  for(auto it=c.recent.begin();it!=c.recent.end();++it){
   auto &d=**it;
   if(d.view.start==view.start&&d.view.count==view.count&&d.columns==columns){
    std::rotate(it,it+1,c.recent.end());
    return d.ready?c.recent.back():nullptr;
   }
  }
  while(c.pixels+columns>maxPixels||c.recent.size()>=256){
   c.pixels-=c.recent.front()->columns;
   c.recent.erase(c.recent.begin());
  }
  auto d=std::make_shared<Detail>();
  d->view=view;d->columns=columns;
  c.recent.push_back(d);
  c.pixels+=columns;
  std::weak_ptr<Cache> owner=cache;
  std::weak_ptr<Detail> pending=d;
  dispatch_async(queue(),^{
   auto live=owner.lock();
   auto request=pending.lock();
   if(!live||!request)return;
   bool ok=request->fill(live->file);
   std::lock_guard guard(live->lock);
   if(!ok){live->failed=true;return;}
   // A superseded request cannot trigger a redraw of an unrelated view.
   if(request.use_count()==1)return;
   request->ready=true;
   // Publish the per-source value before notifying the global poller.
   ++live->revision;
   ++revisionCounter;
  });
  return {};
 }
 static uint64_t revision(){return revisionCounter.load();}
 uint64_t detailRevision()const{return cache->revision.load();}
 unsigned frames()const{return cache->file.frames;}
 size_t storageBytes()const{
  // Charge the full detail budget up front, even before the first zoom.
  size_t bytes=maxPixels*sizeof(Pair);
  for(auto &level:levels)bytes+=level.capacity()*sizeof(Pair);
  return bytes;
 }
};
