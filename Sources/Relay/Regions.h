#pragma once
#include <algorithm>
#include <vector>
#include "Transport.h"
#include "StreamReader.h"
#include "StreamMedia.h"

// Capacity charged by both history and on-demand resource accounting.
// The stream waveform and audio reader have separate handles to one file.
struct MediaFootprint {
 uint64_t assets=0,pcmBytes=0,waveformBytes=0,cacheBytes=0,temporaryBytes=0,descriptors=0;
 uint64_t memoryBytes()const{return pcmBytes+waveformBytes+cacheBytes;}
 void add(const MediaFootprint &other){
  assets+=other.assets;
  pcmBytes+=other.pcmBytes;
  waveformBytes+=other.waveformBytes;
  cacheBytes+=other.cacheBytes;
  temporaryBytes+=other.temporaryBytes;
  descriptors+=other.descriptors;
 }
};

// A schedule owns only the extra files referenced on that lane. Their stable
// addresses let the callback read raw PCM without ARC or path lookups.
@interface RegionAsset : NSObject {
 @public SampleData sample;
 std::unique_ptr<StreamReader> reader;
 bool direct;
 NSDictionary *warpSpec;
 NSString *warpSource;
}
-(MediaFootprint)footprint;
-(size_t)storageBytes;
@end
@implementation RegionAsset
-(MediaFootprint)footprint{
 MediaFootprint usage;
 usage.assets=1;
 if(reader){
  usage.cacheBytes=reader->storageBytes();
  usage.waveformBytes=sample.streamWave->storageBytes();
  usage.descriptors=2;
  if(!direct)usage.temporaryBytes=uint64_t(sample.frames())*2*sizeof(float);
 }else{
  usage.pcmBytes=sample.pcm.capacity()*sizeof(float);
  usage.waveformBytes=sample.waveform.storageBytes();
 }
 return usage;
}
-(size_t)storageBytes{return [self footprint].memoryBytes();}
@end
typedef NSDictionary<NSString *,RegionAsset *> RegionSources;

static void attachStream(RegionAsset *asset,const StreamMedia &media){
 auto reader=std::make_unique<StreamReader>();
 auto wave=std::make_shared<StreamWaveform>();
 require(reader->open(media.fd,media.offset,media.frames),@"Cannot prepare audio stream");
 require(wave->build(media.fd,media.offset,media.frames),@"Cannot build waveform");
 asset->reader=std::move(reader);
 asset->sample.streamWave=std::move(wave);
 asset->direct=media.direct;
}

static RegionAsset *decodeRegionSource(NSString *path,double rate){
 RegionAsset *asset=[RegionAsset new];
 @try{
  auto media=StreamMedia::open(path,rate);
  if(!media)asset->sample=decodeSample(path,rate);
  else{
   attachStream(asset,*media);
  }
 }
 @catch(NSException *e){
  @throw [NSException exceptionWithName:@"RegionMedia" reason:[NSString stringWithFormat:@"%@ — %@",path,e.reason]
                               userInfo:@{@"code":@"media_error"}];
 }
 return asset;
}

#include "WarpMedia.h"

static RegionSources *loadRegionSources(NSArray *tracks,double rate,NSDictionary *header=nil,unsigned bpm=0){
 NSMutableDictionary *assets=[NSMutableDictionary dictionary];
 for(NSDictionary *track in tracks){
  for(NSDictionary *region in track[@"regions"]){
   if(NSDictionary *warp=region[@"warp"]){
    NSString *path=region[@"source"]?:track[@"source"];
    NSString *key=Warp::key(warp);
    RegionAsset *existing=assets[key];
    if(existing)Warp::verify(existing,path,warp);
    else assets[key]=Warp::prepare(path,warp,[header[@"sampleRate"] unsignedIntValue],bpm,rate);
    continue;
   }
   NSString *path=region[@"source"];
   if(!path||assets[path])continue;
   assets[path]=decodeRegionSource(path,rate);
  }
 }
 return assets;
}

// Immutable once published. Intervals are half-open, in device frames.
// No cursor to chase on seek, resume, or edit during playback.
struct RegionSchedule {
 struct Span { unsigned start,end,source,count; const SampleData *asset; const StreamReader *reader=nullptr; };
 RegionSources *sources=nil;
 unsigned loop=0;
 std::vector<Span> spans;
 std::vector<const StreamWaveform *> waveforms;
 bool streamed()const{return !waveforms.empty();}
 uint64_t detailRevision()const{
  uint64_t sum=0;
  for(auto *wave:waveforms)sum+=wave->detailRevision();
  return sum;
 }

 // First interval whose exclusive end is after the requested frame.
 auto firstAfter(double frame)const noexcept{
  return std::upper_bound(spans.begin(),spans.end(),frame,[](double f,const Span &s){return f<s.end;});
 }

 // Playback and read-ahead use exactly the same trim and wrap arithmetic.
 template<class Visit> void visit(uint64_t frame,unsigned count,Visit consume)const noexcept{
  unsigned offset=0;
  if(!loop||spans.empty())return;
  unsigned at=frame%loop;
  while(count){
   unsigned n=std::min(count,loop-at);
   auto it=firstAfter(at);
   for(;it!=spans.end()&&it->start<at+n;++it){
    unsigned begin=std::max(at,it->start),end=std::min(at+n,it->start+it->count);
    if(begin>=end)continue;
    consume(*it,it->source+(begin-it->start),offset+(begin-at),end-begin);
   }
   offset+=n;count-=n;at=0;
  }
 }
 // Sequential reads already queue the next two pages. Only discontinuities
 // need additional requests. A short audition loop needs at most one cycle.
 void prefetchEdits(const TransportPlan &plan,unsigned horizon)const noexcept{
  if(plan.end)horizon=unsigned(std::min<uint64_t>(horizon,plan.end-plan.start));
  plan.read(horizon,[&](uint64_t frame,unsigned segment,unsigned count){
   visit(frame,std::min(count,loop),[&](const Span &span,unsigned source,unsigned offset,unsigned){
    if(span.reader&&(segment||offset||source==span.source))span.reader->prefetch(source);
   });
  });
 }
 bool prime(uint64_t frame,unsigned count)const noexcept{
  bool ready=true;
  visit(frame,std::min(count,loop),[&](const Span &span,unsigned source,unsigned,unsigned n){
   if(!span.reader)return;
   span.reader->prefetch(source);
   ready&=span.reader->ready(source,n)||span.reader->failed();
  });
  return ready;
 }
 void read(const float *pcm,uint64_t frame,float *left,float *right,unsigned count)const noexcept{
  std::fill_n(left,count,0.f);std::fill_n(right,count,0.f);
  visit(frame,count,[&](const Span &span,unsigned source,unsigned offset,unsigned n){
   if(span.reader){
    span.reader->read(source,left+offset,right+offset,n);
    return;
   }
   auto in=(span.asset?span.asset->pcm.data():pcm)+2*source;
   for(unsigned j=offset;j<offset+n;++j){left[j]=*in++;right[j]=*in++;}
  });
 }
};

static bool regionString(id s){return [s isKindOfClass:NSString.class]&&[s length]>0&&[s length]<=255;}
static NSDictionary *linearArrangement(unsigned hz){
 return @{@"sampleRate":@(hz),@"loopFrames":@(hz*MediaLimits::arrangementSeconds),@"fitContent":@YES};
}
static bool validArrangement(NSDictionary *header){
 return [header isKindOfClass:NSDictionary.class]&&integerIn(header[@"sampleRate"],8000,192000)&&
        integerIn(header[@"loopFrames"],1,[header[@"sampleRate"] unsignedIntValue]*MediaLimits::arrangementSeconds);
}
static unsigned regionFrame(unsigned frame,double from,double to){
 return unsigned(std::llround(double(frame)*to/from));
}
static RegionSchedule compileRegions(NSArray *rows,NSDictionary *header,double deviceRate,unsigned sourceFrames,RegionSources *available=nil){
 RegionSchedule plan;
 if(!rows)return plan;
 require(validArrangement(header)&&[rows isKindOfClass:NSArray.class]&&rows.count<=4096,@"Invalid region list or arrangement");
 unsigned hz=[header[@"sampleRate"] unsignedIntValue],loop=[header[@"loopFrames"] unsignedIntValue];
 auto convert=[&](unsigned f){return regionFrame(f,hz,deviceRate);};
 plan.loop=convert(loop);
 require(plan.loop>0,@"Loop too short at the device sample rate");
 NSMutableSet *ids=[NSMutableSet set];
 NSMutableDictionary *used=[NSMutableDictionary dictionary];
 unsigned previous=0;
 for(NSDictionary *r in rows){
  require([r isKindOfClass:NSDictionary.class]&&regionString(r[@"id"])&&![ids containsObject:r[@"id"]]&&
          (!r[@"name"]||regionString(r[@"name"])),@"Invalid or duplicate region ID or name");
  [ids addObject:r[@"id"]];
  require(integerIn(r[@"startFrame"],0,loop-1)&&integerIn(r[@"lengthFrames"],1,loop)&&
          integerIn(r[@"sourceOffsetFrames"],0,hz*MediaLimits::arrangementSeconds),@"Invalid region frame coordinates");
  unsigned a=[r[@"startFrame"] unsignedIntValue],b=a+[r[@"lengthFrames"] unsignedIntValue];
  unsigned offset=[r[@"sourceOffsetFrames"] unsignedIntValue];
  require(a>=previous,@"Regions overlap or are out of order");
  require(b<=loop,@"Region exceeds arrangement loop");
  unsigned start=convert(a),end=convert(b),source=convert(offset);
  require(start<end,@"Region too short at the device sample rate");
  NSString *path=r[@"warp"]?Warp::key(r[@"warp"]):r[@"source"];
  RegionAsset *asset=path?available[path]:nil;
  if(path){
   require(asset!=nil,@"Source is not loaded on this track. Use regions-place.");
   used[path]=asset;
  }
  const SampleData *sample=asset?&asset->sample:nullptr;
  unsigned frames=sample?sample->frames():sourceFrames;
  // SRC can round the decoded EOF and timeline boundaries independently.
  // Keep the exact start and zero-fill any fractional shortage at EOF.
  require(source<frames&&convert(offset+b-a)<=frames+(deviceRate!=hz),@"Region exceeds source audio");
  auto *reader=asset?asset->reader.get():nullptr;
  plan.spans.push_back({start,end,source,std::min(end-start,frames-source),sample,reader});
  previous=b;
 }
 if(used.count)plan.sources=[used copy];
 for(RegionAsset *asset in used.allValues)
  if(asset->reader)plan.waveforms.push_back(asset->sample.streamWave.get());
 return plan;
}
