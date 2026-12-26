// Transient arrangement selection is scoped to a project. A track UUID plus
// lane and clip UUID survives row reordering and avoids UI pointer lifetimes.
static NSDictionary *clipRef(NSString *track,NSString *lane,NSString *key){
 return @{@"track":track,@"lane":lane,@"id":key};
}
static NSArray *laneParts(NSDictionary *row,NSString *lane){
 return [lane isEqual:@"audio"]?row[@"regions"]:midiLaneForTrack(row)[@"placements"];
}
static NSDictionary *pointAt(NSString *track,uint64_t tick){
 return @{@"track":track,@"tick":@(tick)};
}
static void selectPoint(NSDictionary *point){
 require(integerIn(point[@"tick"],0,UINT32_MAX),@"Invalid insertion tick");
 trackIndex(point);
 selectRegion(nil);
 editFocus={};
 insertion=point;
 selectionToken=NSUUID.UUID.UUIDString;
 refreshRangeUI();
}
static void selectClips(NSArray *refs){
 require([refs isKindOfClass:NSArray.class],@"Expected clips");
 NSMutableDictionary *lanes=[NSMutableDictionary dictionary];
 for(NSDictionary *ref in refs){
  require([ref isKindOfClass:NSDictionary.class]&&ref.count==3&&
          [ref[@"track"] isKindOfClass:NSString.class]&&[ref[@"id"] isKindOfClass:NSString.class]&&
          [@[@"audio",@"midi"] containsObject:ref[@"lane"]],@"Invalid clip reference");
  NSString *key=ref[@"track"],*lane=ref[@"lane"];
  if(!lanes[key])lanes[key]=[NSMutableDictionary dictionary];
  if(!lanes[key][lane])lanes[key][lane]=[NSMutableSet set];
  [lanes[key][lane] addObject:ref[@"id"]];
 }
 NSUInteger found=0;
 BeatClock clock{[engine.project.arrangement[@"sampleRate"] doubleValue],double(engine.project.bpm)};
 ClipCue cue;
 uint64_t low=UINT64_MAX,high=0;
 for(NSDictionary *row in engine.project.tracks){
  NSString *key=row[@"id"];
  for(NSString *lane in lanes[key]){
   bool audio=[lane isEqual:@"audio"];
   for(NSDictionary *part in laneParts(row,lane)){
    if(![lanes[key][lane] containsObject:part[@"id"]])continue;
    ++found;
    uint64_t start=[part[@"startFrame"] unsignedLongLongValue];
    uint64_t a=audio?uint64_t(clock.tick(start)):[part[@"startTick"] unsignedLongLongValue];
    uint64_t b=audio?clock.lower(start+[part[@"lengthFrames"] unsignedLongLongValue]):a+midiDurationTicks(part);
    if(a<low){low=a;cue={audio?ClipCue::Region:ClipCue::Midi,key,part[@"id"]};}
    high=std::max(high,b);
   }
  }
 }
 expect(found==refs.count,@"not_found",@"Missing or duplicate clip reference");
 selectRegion(nil);editFocus={};
 clipCue=cue;
 selectedClips=found?[refs copy]:nil;selectedLanes=found?lanes:nil;
 selectionToken=NSUUID.UUID.UUIDString;
 clipBounds=found?@{@"startTick":@(low),@"endTick":@(high)}:nil;
 refreshRangeUI();
}
static void selectAllClips(){
 NSMutableArray *refs=[NSMutableArray array];
 for(NSDictionary *row in engine.project.tracks)
  for(NSString *lane in @[@"audio",@"midi"])
   for(NSDictionary *clip in laneParts(row,lane))
    [refs addObject:clipRef(row[@"id"],lane,clip[@"id"])];
 selectClips(refs);
}
static NSArray *currentClips(){
 if(selectedClips.count)return selectedClips;
 if(clipCue.clip&&clipCue.frame())return @[clipRef(clipCue.track,clipCue.kind==ClipCue::Region?@"audio":@"midi",clipCue.clip)];
 return @[];
}
static NSDictionary *selectionState(){
 return @{@"selectionId":selectionToken,@"insertion":insertion?:NSNull.null,@"clips":currentClips(),
          @"range":rangeSelection?:NSNull.null};
}
static void setSelection(NSDictionary *q){
 checkFields(q,@[@"tick",@"clips",@"all",@"selectionId"]);
 expect([selectionToken isEqual:q[@"selectionId"]],@"conflict",@"Read the current selection again");
 require(!!q[@"tick"]+!!q[@"clips"]+!!q[@"all"]==1,@"Specify tick, clips or all");
 if(q[@"tick"]){
  require(integerIn(q[@"tick"],0,UINT32_MAX),@"Expected integer tick");
  selectPoint(pointAt(textField(q,@"track"),[q[@"tick"] unsignedIntValue]));
 }
 else{
  require(!q[@"track"],@"Specify track only with tick");
  if(q[@"clips"])selectClips(q[@"clips"]);
  else{require(clipFlag(q[@"all"])&&[q[@"all"] boolValue],@"Expected all=true");selectAllClips();}
 }
}

static NSDictionary *selectionHead(){
 if(insertion)return insertion;
 if(rangeSelection){
  NSArray *tracks=rangeSelection[@"tracks"];
  bool backwards=[extensionAnchor[@"tick"] isEqual:rangeSelection[@"endTick"]];
  return pointAt([extensionAnchor[@"track"] isEqual:tracks.lastObject]?tracks.firstObject:tracks.lastObject,
                 [rangeSelection[backwards?@"startTick":@"endTick"] unsignedIntValue]);
 }
 if(auto frame=clipCue.frame())
  return pointAt(clipCue.track,llround(BeatClock{rate,double(engine.transport.bpm())}.tick(*frame)));
 return nil;
}
static void extendTo(NSDictionary *point){
 auto anchor=extensionAnchor?:selectionHead();
 if(!anchor){selectPoint(point);return;}
 unsigned a=trackIndex(anchor),b=trackIndex(point);
 unsigned x=[anchor[@"tick"] unsignedIntValue],y=[point[@"tick"] unsignedIntValue];
 if(x==y)selectPoint(point);
 else{
  NSRange indices=NSMakeRange(std::min(a,b),1+std::max(a,b)-std::min(a,b));
  rangeGesture([[engine.project.tracks subarrayWithRange:indices] valueForKey:@"id"],std::min(x,y),std::max(x,y),0);
 }
 extensionAnchor=anchor;
}
