#pragma once
#include <algorithm>
#include <vector>

// A schedule owns only the extra files referenced on that lane. Their stable
// addresses let the callback read raw PCM without ARC or path lookups.
@interface RegionAsset : NSObject {
 @public SampleData sample;
}
-(size_t)storageBytes;
@end
@implementation RegionAsset
-(size_t)storageBytes{
 return sample.pcm.capacity()*sizeof(float)+sample.waveform.storageBytes();
}
@end
typedef NSDictionary<NSString *,RegionAsset *> RegionSources;

static RegionAsset *decodeRegionSource(NSString *path,double rate){
 RegionAsset *asset=[RegionAsset new];
 @try{asset->sample=decodeSample(path,rate);}
 @catch(NSException *e){
  @throw [NSException exceptionWithName:@"RegionMedia" reason:[NSString stringWithFormat:@"%@ — %@",path,e.reason]
                               userInfo:@{@"code":@"media_error"}];
 }
 return asset;
}

static RegionSources *loadRegionSources(NSArray *tracks,double rate){
 NSMutableDictionary *assets=[NSMutableDictionary dictionary];
 for(NSDictionary *track in tracks){
  for(NSDictionary *region in track[@"regions"]){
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
 struct Span { unsigned start,end,source,count; const SampleData *asset; };
 RegionSources *sources=nil;
 unsigned loop=0;
 std::vector<Span> spans;

 // First interval whose exclusive end is after the requested frame.
 auto firstAfter(double frame)const noexcept{
  return std::upper_bound(spans.begin(),spans.end(),frame,[](double f,const Span &s){return f<s.end;});
 }

 void read(const float *pcm,uint64_t frame,float *left,float *right,unsigned count)const noexcept{
  std::fill_n(left,count,0.f);std::fill_n(right,count,0.f);
  if(!loop||spans.empty())return;
  unsigned at=frame%loop;
  while(count){
   unsigned n=std::min(count,loop-at);
   auto it=firstAfter(at);
   for(;it!=spans.end()&&it->start<at+n;++it){
    unsigned begin=std::max(at,it->start),end=std::min(at+n,it->start+it->count);
    if(begin>=end)continue;
    auto in=(it->asset?it->asset->pcm.data():pcm)+2*(it->source+(begin-it->start));
    for(unsigned j=begin-at;j<end-at;++j){left[j]=*in++;right[j]=*in++;}
   }
   left+=n;right+=n;count-=n;at=0;
  }
 }
};

static bool regionString(id s){return [s isKindOfClass:NSString.class]&&[s length]>0&&[s length]<=255;}
static bool validArrangement(NSDictionary *header){
 return [header isKindOfClass:NSDictionary.class]&&integerIn(header[@"sampleRate"],8000,192000)&&
        integerIn(header[@"loopFrames"],1,[header[@"sampleRate"] unsignedIntValue]*3600);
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
          integerIn(r[@"sourceOffsetFrames"],0,hz*120),@"Invalid region frame coordinates");
  unsigned a=[r[@"startFrame"] unsignedIntValue],b=a+[r[@"lengthFrames"] unsignedIntValue];
  unsigned offset=[r[@"sourceOffsetFrames"] unsignedIntValue];
  require(a>=previous,@"Regions overlap or are out of order");
  require(b<=loop,@"Region exceeds arrangement loop");
  unsigned start=convert(a),end=convert(b),source=convert(offset);
  require(start<end,@"Region too short at the device sample rate");
  NSString *path=r[@"source"];
  RegionAsset *asset=path?available[path]:nil;
  if(path){
   require(asset!=nil,@"Source is not loaded on this track. Use regions-place.");
   used[path]=asset;
  }
  const SampleData *sample=asset?&asset->sample:nullptr;
  unsigned frames=sample?unsigned(sample->pcm.size()/2):sourceFrames;
  // SRC can round the decoded EOF and timeline boundaries independently.
  // Keep the exact start and zero-fill any fractional shortage at EOF.
  require(source<frames&&convert(offset+b-a)<=frames+(deviceRate!=hz),@"Region exceeds source audio");
  plan.spans.push_back({start,end,source,std::min(end-start,frames-source),sample});
  previous=b;
 }
 if(used.count)plan.sources=[used copy];
 return plan;
}
