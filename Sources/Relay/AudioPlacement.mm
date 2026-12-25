// The WAV retains the whole performance. The visible arrangement references
// the last visit to each position, including the partial pass at Stop.
namespace AudioPlacement {
struct Span {
 unsigned start,end,offset;
};

static std::vector<Span> spans(uint64_t start,uint64_t frames,unsigned hz,unsigned projectHz,
                               uint64_t loopStart,uint64_t loopEnd){
 require(frames&&frames<=hz*MediaLimits::arrangementSeconds,@"Recorded audio must fit within the arrangement");
 uint64_t limit=hz*MediaLimits::arrangementSeconds;
 require(loopEnd?(loopStart<=start&&start<loopEnd&&loopEnd<=limit):(!loopStart&&start<=limit-frames),
         @"Recording is outside the arrangement");
 std::vector<Span> result;
 auto add=[&](uint64_t at,uint64_t count,uint64_t offset){
  auto convert=[&](uint64_t f){return regionFrame(unsigned(f),hz,projectHz);};
  unsigned a=convert(at),b=convert(at+count);
  if(a!=b)result.push_back({a,b,convert(offset)});
 };
 if(!loopEnd)add(start,frames,0);
 else{
  // At most one period survives, hence at most two intervals in timeline
  // order. Never enumerate every pass or copy samples to form those clips.
  uint64_t period=loopEnd-loopStart,keep=std::min(frames,period),skip=frames-keep;
  uint64_t at=loopStart+(start-loopStart+skip)%period;
  uint64_t tail=std::min(keep,loopEnd-at);
  if(keep>tail)add(loopStart,keep-tail,skip+tail);
  add(at,tail,skip);
 }
 require(!result.empty(),@"Recording is shorter than one arrangement frame");
 return result;
}

static NSMutableArray *replace(NSDictionary *track,NSString *path,const std::vector<Span> &spans){
 NSMutableArray *rows=[NSMutableArray array];
 for(NSDictionary *region in track[@"regions"]){
  unsigned start=[region[@"startFrame"] unsignedIntValue],end=start+[region[@"lengthFrames"] unsignedIntValue];
  unsigned cursor=start;
  bool first=true;
  // The first surviving piece keeps the original ID. Splits inherit every
  // other attribute, including source, color and original trim offset.
  auto keep=[&](unsigned until){
   if(until<=cursor)return;
   if(cursor==start&&until==end){[rows addObject:region];return;}
   NSMutableDictionary *part=[region mutableCopy];
   if(!first)part[@"id"]=NSUUID.UUID.UUIDString;
   part[@"startFrame"]=@(cursor);
   part[@"lengthFrames"]=@(until-cursor);
   part[@"sourceOffsetFrames"]=@([region[@"sourceOffsetFrames"] unsignedIntValue]+cursor-start);
   [rows addObject:part];
   first=false;
  };
  for(auto span:spans){
   if(span.start>=end)break;
   if(span.end<=cursor)continue;
   keep(span.start);
   cursor=span.end;
  }
  keep(end);
 }
 NSString *name=[track[@"name"] stringByAppendingString:@" Take"];
 if(!regionString(name))name=@"Audio Take";
 for(auto span:spans){
  [rows addObject:@{@"id":NSUUID.UUID.UUIDString,@"name":name,@"source":path,
                    @"startFrame":@(span.start),@"lengthFrames":@(span.end-span.start),
                    @"sourceOffsetFrames":@(span.offset)}];
 }
 return rows;
}
}

// Input timing uses the captured device clock. The caller owns the staged
// files until a complete, revision-checked batch has succeeded.
[[maybe_unused]] static void placeAudioTake(NSArray<NSDictionary *> *destinations,RegionSources *assets,
                            uint64_t startFrame,uint64_t frames,unsigned deviceRate,
                            uint64_t loopStart,uint64_t loopEnd,NSString *client){
 expect(deviceRate>=8000&&deviceRate<=192000&&deviceRate==lround(rate),
        @"conflict",@"Audio device rate changed while recording");
 require(destinations.count&&destinations.count<=engine.voices.size(),@"Invalid recording destinations");
 NSDictionary *header=engine.project.arrangement;
 unsigned hz=header?[header[@"sampleRate"] unsignedIntValue]:deviceRate;
 auto spans=AudioPlacement::spans(startFrame,frames,deviceRate,hz,loopStart,loopEnd);
 unsigned extent=loopEnd?regionFrame(unsigned(loopEnd),deviceRate,hz):spans.back().end;
 // A fresh arrangement must not immediately repeat the take when Record
 // is released but transport keeps running. Fit uses actual clip ends.
 if(!header)header=linearArrangement(hz);
 else if([header[@"loopFrames"] unsignedIntValue]<extent)
  header=@{@"sampleRate":@(hz),@"loopFrames":@(extent)};
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 for(NSDictionary *destination in destinations){
  unsigned i=trackIndex(destination);
  NSString *key=destination[@"track"],*path=textField(destination,@"path");
  require(!changes[key]&&engine.voices[i]->sampler,@"Expected a distinct sample track per recording");
  require(![engine.project.tracks[i][@"loopEnabled"] boolValue],@"Disable full-sample looping before recording audio");
  RegionAsset *asset=assets[path];
  require(path.isAbsolutePath&&asset&&asset->sample.frames()==frames,@"Missing or incomplete recorded audio");
  auto rows=AudioPlacement::replace(engine.project.tracks[i],path,spans);
  changes[key]=@{@"regions":rows,@"loopEnabled":@NO};
 }
 commitRegions(header,changes,{client},assets);
}
