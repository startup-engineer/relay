#pragma once
#include <algorithm>
#include <vector>

// Immutable once published. Intervals are half-open, in device frames.
// No cursor to chase on seek, resume, or edit during playback.
struct RegionSchedule {
 struct Span { unsigned start,end,source; };
 unsigned loop=0;
 std::vector<Span> spans;

 void read(const float *pcm,uint64_t frame,float *left,float *right,unsigned count)const noexcept{
  std::fill_n(left,count,0.f);std::fill_n(right,count,0.f);
  if(!loop||spans.empty())return;
  unsigned at=frame%loop;
  while(count){
   unsigned n=std::min(count,loop-at);
   auto it=std::lower_bound(spans.begin(),spans.end(),at,[](Span s,unsigned f){return s.end<=f;});
   for(;it!=spans.end()&&it->start<at+n;++it){
    unsigned begin=std::max(at,it->start),end=std::min(at+n,it->end);
    auto in=pcm+2*(it->source+(begin-it->start));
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
static RegionSchedule compileRegions(NSArray *rows,NSDictionary *header,double deviceRate,unsigned sourceFrames){
 RegionSchedule plan;
 if(!rows)return plan;
 require(validArrangement(header)&&[rows isKindOfClass:NSArray.class]&&rows.count<=4096,@"Invalid region list or arrangement");
 unsigned hz=[header[@"sampleRate"] unsignedIntValue],loop=[header[@"loopFrames"] unsignedIntValue];
 auto convert=[&](unsigned f){return regionFrame(f,hz,deviceRate);};
 plan.loop=convert(loop);
 require(plan.loop>0,@"Loop too short at the device sample rate");
 NSMutableSet *ids=[NSMutableSet set];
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
  // Source and placement may have different fractional phases after SRC.
  // Preserve the timeline interval and clamp at most one rounding frame at EOF.
  require(convert(offset+b-a)<=sourceFrames&&end-start<=sourceFrames&&
          uint64_t(source)+end-start<=uint64_t(sourceFrames)+1,@"Region exceeds source audio");
  plan.spans.push_back({start,end,std::min(source,sourceFrames-(end-start))});
  previous=b;
 }
 return plan;
}
