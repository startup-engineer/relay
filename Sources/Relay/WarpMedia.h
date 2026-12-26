#pragma once

extern "C" bool relay_stretch(const float *,unsigned,float *,unsigned,unsigned,unsigned,const unsigned *,unsigned);
extern "C" bool relay_warp_frames(unsigned,unsigned,const unsigned *,unsigned *,unsigned,unsigned *);

namespace Warp {
static NSArray *modes(){return @[@"stretch",@"re-pitch",@"beats"];}
static NSString *key(NSDictionary *warp){
 require([warp isKindOfClass:NSDictionary.class]&&[warp[@"id"] isKindOfClass:NSString.class]&&
         [[NSUUID alloc] initWithUUIDString:warp[@"id"]],@"Invalid warp identity");
 return [@"warp:" stringByAppendingString:warp[@"id"]];
}
static void verify(RegionAsset *asset,NSString *path,NSDictionary *spec){
 require([asset->warpSource isEqual:path]&&[asset->warpSpec isEqual:spec],@"Conflicting warp identities");
}

static std::vector<unsigned> boundaries(NSArray *markers,unsigned hz,unsigned bpm,unsigned sourceFrames,unsigned *window=nullptr){
 require([markers isKindOfClass:NSArray.class]&&markers.count>=2&&markers.count<=4096,@"Expected 2–4096 warp markers");
 std::vector<unsigned> pairs,frames(markers.count);
 for(NSDictionary *marker in markers){
  require([marker isKindOfClass:NSDictionary.class]&&marker.count==2&&
    integerIn(marker[@"sourceFrame"],0,sourceFrames)&&integerIn(marker[@"tick"],0,UINT32_MAX),@"Invalid warp marker");
  pairs.push_back([marker[@"sourceFrame"] unsignedIntValue]);
  pairs.push_back([marker[@"tick"] unsignedIntValue]);
 }
 require(pairs[pairs.size()-2]==sourceFrames&&relay_warp_frames(hz,bpm,pairs.data(),frames.data(),unsigned(frames.size()),window)&&
         frames.back()<=hz*MediaLimits::arrangementSeconds,@"Markers must start at zero, increase on both axes and span the source within the timeline");
 return frames;
}

// Prepare bounded stereo windows on a loader. Long renders are unlinked
// scratch files owned by the same cache and waveform readers as recordings.
static RegionAsset *prepare(NSString *path,NSDictionary *spec,unsigned hz,unsigned bpm,unsigned rate){
 key(spec);
 unsigned limit=hz*MediaLimits::arrangementSeconds;
 NSUInteger mode=[modes() indexOfObject:spec[@"mode"]?:NSNull.null];
 require(mode!=NSNotFound&&integerIn(spec[@"sourceOffsetFrames"],0,limit)&&integerIn(spec[@"sourceFrames"],1,limit)&&
         integerIn(spec[@"ticks"],1,UINT32_MAX)&&integerIn(spec[@"renderFrames"],1,limit),@"Invalid warp settings");
 NSArray *markers=spec[@"markers"];
 unsigned length=[spec[@"sourceFrames"] unsignedIntValue];
 auto frames=boundaries(markers,hz,bpm,length);
 require([markers.lastObject[@"tick"] isEqual:spec[@"ticks"]]&&frames.back()==[spec[@"renderFrames"] unsignedIntValue],@"Warp timing does not match project");
 auto convert=[&](uint64_t n){return unsigned(llround(double(n)*rate/hz));};
 unsigned start=convert([spec[@"sourceOffsetFrames"] unsignedIntValue]),total=convert(frames.back());
 auto file=StreamMedia::open(path,rate);
 SampleData pcm;
 if(!file)pcm=decodeSample(path,rate);
 unsigned available=file?file->frames:pcm.frames();
 require(start<available&&convert(length)<=available-start+1,@"Warp exceeds source");
 RegionAsset *asset=[RegionAsset new];
 asset->warpSpec=spec;asset->warpSource=path;
 StreamMedia backing;
 bool disk=total>rate*MediaLimits::residentRegionSeconds;
 if(disk)backing.beginBacking();else asset->sample.pcm.reserve(size_t(total)*2);
 std::vector<float> in,out,tail;
 unsigned a=0,b=0;
 for(unsigned i=1;i<frames.size();i++){
  unsigned x=std::min(convert([markers[i][@"sourceFrame"] unsignedIntValue]),available-start),y=convert(frames[i]);
  require(x>a&&y>b,@"Markers collapse at device rate");
  unsigned src=x-a,dst=y-b;
  require(uint64_t(src)*16>=dst&&uint64_t(dst)*16>=src,@"Warp ratio must be between 1/16 and 16");
  unsigned parts=1+(std::max(src,dst)-1)/(rate*8);
  for(unsigned j=0;j<parts;j++){
   unsigned from=uint64_t(j)*dst/parts,to=uint64_t(j+1)*dst/parts;
   unsigned end=to+(j+1<parts?rate*30/1000:0);
   auto at=[&](unsigned n){return unsigned(uint64_t(n)*src/dst);};
   unsigned offset=a+at(from),n=at(end)-at(from),m=end-from;
   in.resize(2*n);out.resize(2*m);
   if(file)file->readFrames(start+offset,n,in.data());
   else std::copy_n(pcm.pcm.data()+2*(start+offset),2*n,in.data());
   unsigned points[]={0,0,n,m};
   require(relay_stretch(in.data(),n,out.data(),m,rate,unsigned(mode),points,2),@"Unable to stretch audio");
   for(size_t k=0;k<tail.size();k++){
    float t=float(k/2)/float(tail.size()/2);
    out[k]=tail[k]*(1-t)+out[k]*t;
   }
   tail.assign(out.begin()+2*(to-from),out.end());
   if(disk)backing.append(out.data(),to-from);
   else asset->sample.pcm.insert(asset->sample.pcm.end(),out.begin(),out.begin()+2*(to-from));
  }
  a=x;b=y;
 }
 if(disk)attachStream(asset,backing);
 else asset->sample.waveform.build(asset->sample.pcm);
 return asset;
}
}
