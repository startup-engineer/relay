// The original source stays in the region. Edits into a rendered span
// (split, trim, range copy) continue to share the complete warp recipe.
namespace Warp {
static NSDictionary *recipe(NSDictionary *r,NSDictionary *q,unsigned hz,unsigned tempo){
 NSDictionary *old=r[@"warp"];
 NSNumber *offset=old?old[@"sourceOffsetFrames"]:r[@"sourceOffsetFrames"];
 NSNumber *length=old?old[@"sourceFrames"]:r[@"lengthFrames"];
 unsigned n=length.unsignedIntValue;
 NSString *mode=q[@"mode"]?:old[@"mode"]?:@"beats";
 require([modes() containsObject:mode],@"Choose beats, stretch or re-pitch");
 require(!!q[@"bars"]+!!q[@"bpm"]+!!q[@"markers"]<=1,@"Choose bars, source BPM or markers");
 NSArray *markers=q[@"markers"];
 if(!markers){
  if(!q[@"bars"]&&!q[@"bpm"]&&old)markers=old[@"markers"];
  else{
   double beats=double(n)*tempo/(60*hz);
   if(q[@"bars"]){
    require(integerIn(q[@"bars"],1,4500),@"Expected 1–4500 bars");
    beats=4*[q[@"bars"] unsignedIntValue];
   }else if(q[@"bpm"]){
    NSNumber *b=q[@"bpm"];
    require([b isKindOfClass:NSNumber.class]&&b.doubleValue>=20&&b.doubleValue<=999,@"Expected source BPM from 20 to 999");
    beats=double(n)*b.doubleValue/(60*hz);
   }else beats=std::max(1.,exp2(round(log2(beats))));
   markers=@[@{@"tick":@0,@"sourceFrame":@0},@{@"tick":@(llround(beats*BeatClock::ppq)),@"sourceFrame":length}];
  }
 }
 auto frames=boundaries(markers,hz,tempo,n);
 return @{@"id":NSUUID.UUID.UUIDString,@"mode":mode,@"sourceOffsetFrames":offset,@"sourceFrames":length,
          @"ticks":markers.lastObject[@"tick"],@"renderFrames":@(frames.back()),@"markers":markers};
}

static void apply(NSMutableDictionary *r,NSDictionary *next,unsigned hz,unsigned bpm){
 NSDictionary *old=r[@"warp"];
 unsigned a=[r[@"sourceOffsetFrames"] unsignedIntValue],b=a+[r[@"lengthFrames"] unsignedIntValue];
 if(!next){
  unsigned window[]={a,b};
  boundaries(old[@"markers"],hz,bpm,[old[@"sourceFrames"] unsignedIntValue],window);
  r[@"sourceOffsetFrames"]=@([old[@"sourceOffsetFrames"] unsignedIntValue]+window[0]);
  r[@"lengthFrames"]=@(window[1]-window[0]);
  [r removeObjectForKey:@"warp"];
  return;
 }
 double scale=[next[@"renderFrames"] doubleValue];
 if(old)scale/=[old[@"renderFrames"] doubleValue];
 r[@"sourceOffsetFrames"]=old?@(llround(a*scale)):@0;
 r[@"lengthFrames"]=old?@(llround(b*scale)-llround(a*scale)):next[@"renderFrames"];
 r[@"warp"]=next;
}
// A full-loop sampler conversion uses the clip length as its repeat period.
// A linear recording lane or a loop shared with unwarped audio keeps its
// own timebase. Never retime another lane to make a clip fit.
static NSDictionary *followingHeader(NSDictionary *header,NSArray *tracks,NSDictionary *changes,bool tempo){
 if([header[@"fitContent"] boolValue])return header;
 unsigned loop=[header[@"loopFrames"] unsignedIntValue],end=0;
 bool reachedEnd=false;
 for(NSDictionary *track in tracks){
  NSArray *before=track[@"regions"];
  if(!before.count)continue;
  NSArray *after=changes[track[@"id"]][@"regions"];
  if(!after||(!tempo&&(before.count!=1||[before[0][@"startFrame"] unsignedIntValue])))return header;
  for(NSUInteger i=0;i<before.count;i++){
   if(tempo&&!before[i][@"warp"])return header;
   unsigned oldEnd=[before[i][@"startFrame"] unsignedIntValue]+[before[i][@"lengthFrames"] unsignedIntValue];
   reachedEnd|=oldEnd==loop;
   end=std::max(end,[after[i][@"startFrame"] unsignedIntValue]+[after[i][@"lengthFrames"] unsignedIntValue]);
  }
 }
 if(!reachedEnd||end==loop)return header;
 NSMutableDictionary *updated=[header mutableCopy];
 updated[@"loopFrames"]=@(end);
 return updated;
}

struct Prepared {NSMutableDictionary *assets=[NSMutableDictionary dictionary];};
}

static void warpRegion(NSDictionary *q,MediaCompletion done,NSString *client=nil){
 unsigned index=trackIndex(q);
 NSDictionary *track=engine.project.tracks[index],*header=engine.project.arrangement;
 NSMutableArray *rows=[track[@"regions"] mutableCopy];
 NSString *region=textField(q,@"region");
 NSUInteger i=[[rows valueForKey:@"id"] indexOfObject:region];
 expect(rows&&i!=NSNotFound,@"not_found",@"Unknown region");
 require(!isRecording(),@"Finish recording before warping audio");
 require(!q[@"enabled"]||clipFlag(q[@"enabled"]),@"Expected enabled boolean");
 bool on=!q[@"enabled"]||[q[@"enabled"] boolValue];
 NSMutableDictionary *r=[rows[i] mutableCopy];
 require(on||(r[@"warp"]&&!q[@"mode"]&&!q[@"markers"]&&!q[@"bars"]&&!q[@"bpm"]),@"Disable an existing warp without additional settings");
 unsigned hz=[header[@"sampleRate"] unsignedIntValue],bpm=engine.project.bpm,deviceRate=lround(rate);
 NSDictionary *spec=on?Warp::recipe(r,q,hz,bpm):nil;
 Warp::apply(r,spec,hz,bpm);
 rows[i]=r;
 uint64_t revision=documentRevision;
 NSString *path=r[@"source"]?:track[@"source"];
 NSDictionary *changes=@{track[@"id"]:@{@"regions":rows,@"loopEnabled":@NO}};
 loadMedia<Warp::Prepared>(@"Preparing warped audio…",^(Warp::Prepared &job){
  if(on)job.assets[Warp::key(spec)]=Warp::prepare(path,spec,hz,bpm,deviceRate);
  else if(r[@"source"])job.assets[path]=decodeRegionSource(path,deviceRate);
 },^(Warp::Prepared &job){
  checkRevision(revision);
  auto adjusted=Warp::followingHeader(header,engine.project.tracks,changes,false);
  commitRegions(adjusted,changes,{client},job.assets);
 },done);
}

// Publish tempo and all affected schedules together. The inverse keeps
// the previous renders, so undo and redo never require another stretch.
static void prepareWarpTempo(unsigned bpm,NSString *client,MediaCompletion done){
 require(!isRecording(),@"Finish recording before changing tempo");
 auto project=engine.project;
 NSDictionary *header=project.arrangement;
 unsigned hz=[header[@"sampleRate"] unsignedIntValue],deviceRate=lround(rate),oldTempo=project.bpm;
 uint64_t revision=documentRevision;
 NSArray *tracks=project.tracks;
 struct Tempo : Warp::Prepared {NSMutableDictionary *changes=[NSMutableDictionary dictionary];};
 loadMedia<Tempo>(@"Following tempo…",^(Tempo &job){
  NSMutableDictionary *renders=[NSMutableDictionary dictionary];
  for(NSDictionary *track in tracks){
   NSMutableArray *rows=nil;
   NSArray *original=track[@"regions"];
   for(NSUInteger i=0;i<original.count;i++){
    NSDictionary *r=original[i],*old=r[@"warp"];
    if(!old)continue;
    if(!rows)rows=[original mutableCopy];
    NSDictionary *spec=renders[old[@"id"]];
    if(!spec){
     spec=Warp::recipe(r,@{},hz,bpm);
     renders[old[@"id"]]=spec;
     job.assets[Warp::key(spec)]=Warp::prepare(r[@"source"]?:track[@"source"],spec,hz,bpm,deviceRate);
    }
    NSMutableDictionary *edited=[r mutableCopy];
    Warp::apply(edited,spec,hz,oldTempo);
    // Scale the shared origin once so adjacent trims stay sample-contiguous.
    double origin=[r[@"startFrame"] doubleValue]-[r[@"sourceOffsetFrames"] doubleValue];
    long long start=llround(origin*oldTempo/bpm)+[edited[@"sourceOffsetFrames"] longLongValue];
    if(i&&original[i-1][@"warp"]){
     NSDictionary *prev=original[i-1],*left=rows[i-1];
     long long edge=[left[@"startFrame"] longLongValue]+[left[@"lengthFrames"] longLongValue];
     if([prev[@"startFrame"] longLongValue]+[prev[@"lengthFrames"] longLongValue]==[r[@"startFrame"] longLongValue]&&
        std::abs(edge-start)<=1)start=edge;
    }
    edited[@"startFrame"]=@(start);
    rows[i]=edited;
   }
   if(rows)job.changes[track[@"id"]]=@{@"regions":rows,@"loopEnabled":@NO};
  }
 },^(Tempo &job){
  checkRevision(revision);
  auto adjusted=Warp::followingHeader(header,tracks,job.changes,true);
  commitRegions(adjusted,job.changes,{client},job.assets,bpm);
 },done);
}
