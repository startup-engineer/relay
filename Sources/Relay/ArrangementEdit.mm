// The clipboard holds immutable placement documents, never rendered PCM or
// pointers into tracks. Positions stay in their native frame and tick clocks.
namespace ArrangementEdit {
struct Item {
 unsigned row;
 bool audio;
 NSDictionary *part;
 NSString *source;
 RegionAsset *asset;
};
struct Clipboard {
 std::vector<Item> items;
 unsigned row=UINT_MAX;
 uint64_t first=UINT64_MAX,end=0;
 NSString *token=nil;
};
static Clipboard clipboard;
static BeatClock clock(){
 return {[engine.project.arrangement[@"sampleRate"] doubleValue],double(engine.project.bpm)};
}
static uint64_t position(NSDictionary *part,bool audio){
 return [part[audio?@"startFrame":@"startTick"] unsignedLongLongValue];
}
static uint64_t length(NSDictionary *part,bool audio){
 return audio?[part[@"lengthFrames"] unsignedLongLongValue]:midiDurationTicks(part);
}

// Rotate the source at a split. A note spanning the cut gets a new gate on
// the right. Rotation works for repeated placements without expanding loops.
static NSDictionary *slice(NSDictionary *part,bool audio,uint64_t first,uint64_t end,bool fresh){
 auto start=position(part,audio),offset=first-start;
 if(!fresh&&!offset&&end==start+length(part,audio))return part;
 NSMutableDictionary *copy=[part mutableCopy];
 if(fresh)copy[@"id"]=NSUUID.UUID.UUIDString;
 if(audio){
  copy[@"startFrame"]=@(first);copy[@"lengthFrames"]=@(end-first);
  shiftRegionSource(copy,offset);
 }else{
  copy[@"startTick"]=@(first);copy[@"durationTicks"]=@(end-first);
  uint64_t period=[part[@"bars"] unsignedLongLongValue]*BeatClock::bar;
  uint64_t phase=offset%period,limit=std::min(period,end-first);
  NSMutableArray *notes=[NSMutableArray array];
  for(NSDictionary *n in part[@"notes"]){
   uint64_t t=[n[@"tick"] unsignedLongLongValue],gate=[n[@"duration"] unsignedLongLongValue];
   for(auto at:{t,t+period}){
    auto a=std::max(at,phase),b=std::min(at+gate,phase+limit);
    if(a>=b)continue;
    NSMutableDictionary *note=[n mutableCopy];
    note[@"tick"]=@(a-phase);note[@"duration"]=@(b-a);
    [notes addObject:note];
   }
  }
  require(notes.count<=Clip::limit,@"Split would exceed the note limit");
  [notes sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"tick" ascending:YES]]];
  copy[@"notes"]=notes;
 }
 return copy;
}

struct Draft {
 NSMutableDictionary *rows=[NSMutableDictionary dictionary];
 NSMutableDictionary *media=[NSMutableDictionary dictionary];
 NSMutableArray *result=[NSMutableArray array];
 NSMutableArray *lane(unsigned i,bool audio){
  auto row=engine.project.tracks[i];
  NSString *key=row[@"id"],*field=audio?@"regions":@"clip";
  if(!rows[key])rows[key]=[NSMutableDictionary dictionary];
  if(!rows[key][field]){
   rows[key][field]=[laneParts(row,audio?@"audio":@"midi") mutableCopy]?:[NSMutableArray array];
   if(audio)media[key]=[engine.voices[i]->regions.sources mutableCopy]?:[NSMutableDictionary dictionary];
  }
  return rows[key][field];
 }
 void commit(NSString *client){
  for(NSDictionary *row in engine.project.tracks){
   NSMutableDictionary *patch=rows[row[@"id"]];
   if(!patch)continue;
   for(NSString *field in @[@"regions",@"clip"]){
    NSMutableArray *parts=patch[field];
    if(!parts)continue;
    bool audio=[field isEqual:@"regions"];
    [parts sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:audio?@"startFrame":@"startTick" ascending:YES]]];
    uint64_t end=0;
    for(NSDictionary *part in parts){
     auto start=position(part,audio);
     expect(start>=end,audio?@"audio_collision":@"midi_collision",@"Destination overlaps another clip");
     end=start+length(part,audio);
    }
    if(!audio){
     auto old=midiLaneForTrack(row);
     auto bars=std::max<uint64_t>([old[@"bars"] unsignedIntValue],(end+BeatClock::bar-1)/BeatClock::bar);
     require(bars<=maxLaneBars,@"MIDI outside the arrangement");
     patch[field]=parts.count?@{@"bars":@(bars),@"loop":@NO,@"enabled":old[@"enabled"]?:@YES,@"placements":parts}:NSNull.null;
    }
   }
  }
  require(rows.count,@"No editable clips at this position");
  commitRange(rows,{client},false,media);
 }
};

// Read the selected material once. Build the complement only for destructive
// edits. Every input lane remains immutable until all tracks have validated.
static Clipboard collect(Draft &draft,bool remove,bool split){
 Clipboard out;
 auto time=rangeSelection,point=insertion;
 auto refs=currentClips();
 auto selected=selectedLanes;
 if(!selected&&refs.count){
  NSDictionary *ref=refs.firstObject;
  selected=@{ref[@"track"]:@{ref[@"lane"]:[NSSet setWithObject:ref[@"id"]]}};
 }
 bool bounded=time||point;
 if(bounded){
  out.first=[(time[@"startTick"]?:point[@"tick"]) unsignedLongLongValue];
  out.end=time?[time[@"endTick"] unsignedLongLongValue]:out.first;
 }
 for(unsigned i=0;i<engine.voices.size();++i){
  NSDictionary *row=engine.project.tracks[i];
  NSString *key=row[@"id"];
  if(bounded&&!([time[@"tracks"] containsObject:key]||[key isEqual:point[@"track"]]))continue;
  if(bounded)out.row=std::min(out.row,i);
  for(NSString *name in @[@"audio",@"midi"]){
   bool audio=[name isEqual:@"audio"];
   NSSet *ids=selected[key][name];
   if(!bounded&&!ids.count)continue;
   uint64_t left=audio&&bounded?clock().frame(out.first):out.first;
   uint64_t right=audio&&bounded?clock().frame(out.end):out.end;
   NSMutableArray *kept=[NSMutableArray array];
   bool changed=false;
   for(NSDictionary *part in laneParts(row,name)){
    auto start=position(part,audio),end=start+length(part,audio);
    auto a=bounded?std::max(left,start):start,b=bounded?std::min(right,end):end;
    bool hit=bounded?(left<end&&right>start):[ids containsObject:part[@"id"]];
    if(!hit||(split&&start==a&&end==b)){if(remove||split)[kept addObject:part];continue;}
    if(!bounded){
     out.first=std::min(out.first,audio?uint64_t(llround(clock().tick(start))):start);
     out.end=std::max(out.end,audio?clock().lower(end):end);
     out.row=std::min(out.row,i);
    }
    if(remove||split){
     changed=true;
     if(a>start)[kept addObject:slice(part,audio,start,a,false)];
     if(split&&a<b)[kept addObject:slice(part,audio,a,b,a>start)];
     if(b<end)[kept addObject:slice(part,audio,b,end,split||a>start)];
    }
    if(split)continue;
    NSString *path=audio?(part[@"source"]?:row[@"source"]):nil;
    NSString *assetKey=part[@"warp"]?Warp::key(part[@"warp"]):part[@"source"];
    auto &track=*engine.voices[i];
    RegionAsset *asset=audio?(assetKey?track.regions.sources[assetKey]:track.primary):nil;
    out.items.push_back({i,audio,slice(part,audio,a,b,false),path,asset});
   }
   if(changed)[draft.lane(i,audio) setArray:kept];
  }
 }
 require(split||out.items.size(),@"No placed clips selected");
 out.token=NSUUID.UUID.UUIDString;
 return out;
}

static void place(Draft &draft,const Clipboard &data,unsigned row,uint64_t tick,bool move,
                  std::optional<uint64_t> exactFrame={}){
 require(!data.items.empty(),@"Copy clips first");
 auto time=clock();
 for(const auto &item:data.items){
  unsigned dst=row+(item.row-data.row);
  require(dst<engine.voices.size(),@"Not enough destination tracks");
  NSDictionary *target=engine.project.tracks[dst];
  NSString *key=target[@"id"];
  bool audio=item.audio;
  auto parts=draft.lane(dst,audio);
  NSMutableDictionary *part=[item.part mutableCopy];
  if(!move)part[@"id"]=NSUUID.UUID.UUIDString;
  auto start=position(part,audio);
  if(audio){
   require(engine.voices[dst]->sampler&&!engine.voices[dst]->playing,@"Choose an audio lane without source playback");
   int64_t frame=exactFrame?int64_t(*exactFrame):int64_t(time.frame(tick))+int64_t(start)-int64_t(time.frame(data.first));
   require(frame>=0&&frame<frameLimit(engine.project.arrangement),@"Audio outside the arrangement");
   part[@"startFrame"]=@(frame);
   if(!part[@"source"]&&![item.source isEqual:target[@"source"]])part[@"source"]=item.source;
   NSString *path=part[@"warp"]?Warp::key(part[@"warp"]):part[@"source"];
   if(path){
    require(item.asset,@"Missing audio asset");
    RegionAsset *existing=draft.media[key][path];
    require(!existing||existing==item.asset,@"Destination uses another version of this asset");
    draft.media[key][path]=item.asset;
   }
  }else{
   require(!engine.voices[dst]->isReturn&&![target[@"source"] isEqual:@"relay:audio"],@"Choose a MIDI-capable track");
   part[@"startTick"]=@(tick+(start-data.first));
  }
  [parts addObject:part];
  [draft.result addObject:clipRef(key,audio?@"audio":@"midi",part[@"id"])];
 }
}
static void execute(NSString *action,NSString *client=nil,NSDictionary *target=nil,std::optional<uint64_t> frame={}){
 expect(!fileOperationPending()&&!isRecording(),@"busy",@"Finish recording or loading first");
 Draft draft;
 auto originalRange=rangeSelection;
 if([action isEqual:@"paste"]){
  auto point=target?:insertion;
  require(point,@"Choose a paste position");
  place(draft,clipboard,trackIndex(point),[point[@"tick"] unsignedIntValue],false);
 }else if([action isEqual:@"new-midi"]){
  NSArray *tracks=rangeSelection[@"tracks"];
  require(insertion||tracks.count==1,@"Select one track");
  auto point=insertion?:pointAt(tracks.firstObject,[rangeSelection[@"startTick"] unsignedIntValue]);
  uint64_t start=[point[@"tick"] unsignedLongLongValue];
  uint64_t n=rangeSelection?[rangeSelection[@"endTick"] unsignedLongLongValue]-start:BeatClock::bar;
  NSString *key=point[@"track"],*uid=NSUUID.UUID.UUIDString;
  unsigned i=trackIndex(point);
  require(!engine.voices[i]->isReturn&&![engine.project.tracks[i][@"source"] isEqual:@"relay:audio"],@"Choose a MIDI-capable track");
  auto bars=std::min<uint64_t>(16,(n+BeatClock::bar-1)/BeatClock::bar);
  [draft.lane(i,false) addObject:@{@"startTick":@(start),@"durationTicks":@(n),@"id":uid,
     @"name":engine.project.tracks[i][@"name"],@"bars":@(bars),@"enabled":@YES,@"notes":@[]}];
  [draft.result addObject:clipRef(key,@"midi",uid)];
 }else{
  bool copy=[action isEqual:@"copy"],cut=[action isEqual:@"cut"],split=[action isEqual:@"split"];
  bool move=[action isEqual:@"move"],duplicate=[action isEqual:@"duplicate"],erase=[action isEqual:@"delete"];
  require(copy||cut||split||move||duplicate||erase,@"Unknown arrangement action");
  require(split?(insertion||rangeSelection):(!insertion&&(rangeSelection||currentClips().count)),@"Select clips or a time range first");
  auto data=collect(draft,move||erase||cut,split);
  if(copy){clipboard=std::move(data);return;}
  if(move||duplicate){
   if(duplicate&&!target&&rangeSelection)require(data.end+data.end-data.first<=UINT32_MAX,@"Destination outside the arrangement");
   require(!move||target,@"Choose a move destination");
   place(draft,data,target?trackIndex(target):data.row,target?[target[@"tick"] unsignedIntValue]:data.end,move,frame);
  }
  if(cut||erase){
   auto point=pointAt(engine.project.tracks[data.row][@"id"],data.first);
   draft.commit(client);
   if(cut)clipboard=std::move(data);
   selectPoint(point);return;
  }
 }
 draft.commit(client);
 if(originalRange&&[action isEqual:@"duplicate"]&&!target){
  uint64_t start=[originalRange[@"endTick"] unsignedLongLongValue];
  rangeGesture(originalRange[@"tracks"],start,start+start-[originalRange[@"startTick"] unsignedLongLongValue],0);
 }else if(draft.result.count)selectClips(draft.result);
}
static NSDictionary *command(NSDictionary *q,NSString *client){
 checkFields(q,@[@"action",@"selectionId",@"clipboardId",@"tick"]);
 NSString *action=textField(q,@"action");
 expect([q[@"selectionId"] isEqual:selectionToken],@"conflict",@"Read the current selection again");
 if([action isEqual:@"paste"])
  expect([clipboard.token isEqual:q[@"clipboardId"]],@"conflict",@"Clipboard changed. Read range-state again.");
 NSDictionary *target=nil;
 if(q[@"track"]||q[@"tick"]){
  require([@[@"paste",@"move",@"duplicate"] containsObject:action]&&integerIn(q[@"tick"],0,UINT32_MAX),@"Provide a destination track and tick");
  target=pointAt(textField(q,@"track"),[q[@"tick"] unsignedIntValue]);
 }
 execute(action,client,target);
 return rangeState();
}
}

static void transferClip(NSString *key,uint64_t at,bool audio,bool copy,uint64_t revision){
 checkRevision(revision);
 auto point=pointAt(key,audio?llround(ArrangementEdit::clock().tick(at)):at);
 ArrangementEdit::execute(copy?@"duplicate":@"move",nil,point,audio?std::optional<uint64_t>{at}:std::nullopt);
}
