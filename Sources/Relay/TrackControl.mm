static unsigned trackIndex(NSDictionary *q);
#include "TrackHistory.mm"

static NSMutableDictionary *arrangementTrackRow(bool midi,NSString *name){
 NSMutableDictionary *row=[[RelayProject newTrack:midi?@"relay:midi":audioLaneSource kind:midi?@"midi":@"sample"] mutableCopy];
 row[@"name"]=name;row[@"gain"]=@1;
 return row;
}

// Capture only fields this action owns. NSNull restores omitted legacy keys.
static NSDictionary *inverseFields(unsigned i,NSDictionary *values){
 NSDictionary *row=engine.project.tracks[i];
 return @{@"track":row[@"id"],@"values":[row dictionaryWithValuesForKeys:values.allKeys]};
}
static size_t laneBytes(NSArray *lanes){
 size_t bytes=0;
 for(NSDictionary *lane in lanes)bytes+=512+256*[lane[@"points"] count];
 return bytes;
}
// A manual gesture suspends only the lanes it touches. Include their state
// in the same inverse patch as the initial fader value.
static NSDictionary *overrideLanes(unsigned i,NSDictionary *values,NSString *bus=nil){
 NSArray *lanes=engine.project.tracks[i][@"automation"];
 NSMutableArray *next=nil;
 for(NSUInteger j=0;j<lanes.count;++j){
  NSDictionary *lane=lanes[j],*target=lane[@"target"];
  if(![lane[@"enabled"] boolValue])continue;
  if(bus?![target[@"return"] isEqual:bus]:!values[target[@"kind"]])continue;
  if(!next)next=[lanes mutableCopy];
  NSMutableDictionary *copy=[lane mutableCopy];
  copy[@"enabled"]=@NO;
  next[j]=copy;
 }
 if(!next)return values;
 NSMutableDictionary *patch=[values mutableCopy];
 patch[@"automation"]=next;
 return patch;
}
static void applyMix(unsigned i,NSDictionary *values,HistoryEdit edit){
 if(!edit.entry)values=overrideLanes(i,values);
 auto before=inverseFields(i,values);
 if(values[@"automation"]){
  auto draft=[engine.project draft];
  require([draft update:i values:values],@"Invalid mix override");
  auto next=prepareRoutes(draft,engine.voices);
  auto &v=*engine.voices[i];
  auto row=draft.tracks[i];
  publishArrangement([&]() noexcept {engine.routes.swap(next);});
  engine.project=draft;
  engine.syncMix(v,row);
  if(values[@"loopEnabled"])v.playing=[row[@"loopEnabled"] boolValue];
 }else engine.setMix(i,values);
 refreshAutomation(i);
 if(clipCue.kind==ClipCue::Source&&[clipCue.track isEqual:before[@"track"]]&&!engine.voices[i]->playing)clipCue={};
 history.commit(edit,@"mix",before,@"Updated mix",[](HistoryEdit e){
  unsigned index=trackIndex(e.entry);
  applyMix(index,e.entry[@"values"],e);
  [scroll.rows[index] animateMix:Timing{}];
 },nil,laneBytes(before[@"values"][@"automation"]));
 // Replaying a source toggle must never start or rewind the transport.
 if(!headless&&!edit.entry&&[values[@"loopEnabled"] boolValue])requestTransport(RelayKey::Play,PlayFrom::Cursor);
}
static bool commitSampler(unsigned i,NSDictionary *values,HistoryEdit edit){
 auto before=inverseFields(i,values);
 if(!engine.applySamplerFields(i,values))return false;
 history.commit(edit,@"sampler",before,@"Updated sampler",[](HistoryEdit e){
  unsigned index=trackIndex(e.entry);
  require(commitSampler(index,e.entry[@"values"],e),@"Cannot restore sampler settings");
  if(engine.selected()==index){[editorPanel bindSelection];[roll bind];}
 });
 return true;
}
static void renameTrack(unsigned i,NSString *name,HistoryEdit edit){
 NSDictionary *values=@{@"name":name};
 auto before=inverseFields(i,values);
 engine.updateTrack(i,values);
 history.commit(edit,@"rename",before,@"Renamed track",[](HistoryEdit e){
  renameTrack(trackIndex(e.entry),e.entry[@"values"][@"name"],e);
 });
 [scroll.rows[i] showName:name];
 if(engine.voices[i]->isReturn)bindSendColumns();
 if(engine.selected()==i){[editorPanel bindSelection];refreshDevices();}
}
static void reorderTrack(unsigned i,unsigned to,HistoryEdit edit){
 NSDictionary *before=@{@"track":engine.project.tracks[i][@"id"],@"index":@(i)};
 engine.moveTrack(i,to);
 history.commit(edit,@"move",before,@"Moved track",[](HistoryEdit e){
  reorderTrack(trackIndex(e.entry),[e.entry[@"index"] unsignedIntValue],e);
  [studio refresh];
 });
}

static bool trackNumberIn(id value,double low,double high){
 if(![value isKindOfClass:NSNumber.class]||clipFlag(value))return false;
 double n=[value doubleValue];
 return n>=low&&n<=high;
}

static Timing transitionTiming(NSDictionary *q){
 NSNumber *ms=q[@"duration"],*beats=q[@"beats"];
 NSString *ease=q[@"ease"]?:@"smooth";
 require([@[@"smooth",@"linear"] containsObject:ease],@"Use smooth or linear easing");
 require(!(ms&&beats),@"Choose milliseconds or beats");
 if(ms)require(trackNumberIn(ms,0,30000),@"Use 0–30000 ms");
 if(beats){
  require(trackNumberIn(beats,1./64,64),@"Use 1/64–64 beats");
  expect(engine.transport.running(),@"stopped",@"Start playback for beat timing");
 }
 return {beats?beats.doubleValue*60*rate/engine.transport.bpm():ms.doubleValue/1000,
         beats!=nil,bool([ease isEqual:@"linear"])};
}
static void editMix(NSDictionary *q,unsigned i,HistoryEdit edit){
 checkFields(q,@[@"gain",@"pan",@"mute",@"solo",@"loop",@"duration",@"beats",@"ease"]);
 auto &track=*engine.voices[i];
 require(q[@"gain"]||q[@"pan"]||q[@"mute"]||q[@"solo"]||q[@"loop"],@"Provide a mixer change");
 if(q[@"gain"])require(trackNumberIn(q[@"gain"],0,1),@"Gain must be 0–1");
 if(q[@"pan"])require(trackNumberIn(q[@"pan"],-1,1),@"Pan must be −1 to 1");
 for(NSString *key in @[@"mute",@"solo",@"loop"])
  if(q[key])require(clipFlag(q[key]),@"Mute, solo and loop require booleans");
 if([q[@"loop"] boolValue])require(!track.regions.active,@"Remove regions before enabling source playback");
 if(q[@"loop"])require(track.sampler&&!track.audioLane,@"Source playback requires a sampler track");

 NSMutableDictionary *values=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"gain",@"pan",@"mute",@"solo"])if(q[key])values[key]=q[key];
 if(q[@"loop"])values[@"loopEnabled"]=q[@"loop"];
 applyMix(i,values,edit);
}

static void editSampler(NSDictionary *q,unsigned i,HistoryEdit edit){
 auto &track=*engine.voices[i];
 require(track.sampler&&!track.audioLane,@"Select a sampler track");
 if(q[@"choke"])require(clipFlag(q[@"choke"]),@"Choke requires a boolean");
 require(q[@"cuts"]||q[@"rootKey"]||q[@"divisions"]||q[@"choke"],@"Provide a sampler change");
 require(!(q[@"cuts"]&&q[@"divisions"]),@"Use cuts or divisions separately");

 // Validate the complete mapping before publishing it or changing choke.
 auto map=track.slices;
 if(q[@"rootKey"]){
  require(integerIn(q[@"rootKey"],0,127),@"Root key must be 0–127");
  map.root=[q[@"rootKey"] unsignedIntValue];
 }
 if(q[@"divisions"]){
  require(integerIn(q[@"divisions"],1,SliceMap::limit)&&map.divide([q[@"divisions"] unsignedIntValue]),
          @"Use 1–32 divisions within the keyboard range");
 }
 if(NSArray *cuts=q[@"cuts"]){
  require([cuts isKindOfClass:NSArray.class]&&cuts.count>=2&&cuts.count<=SliceMap::limit+1,
          @"Provide 2–33 boundaries including 0 and 1");
  map.count=unsigned(cuts.count-1);
  for(unsigned j=0;j<=map.count;j++){
   require(trackNumberIn(cuts[j],0,1),@"Cut positions must be normalized numbers");
   map.edge[j]=[cuts[j] doubleValue];
  }
 }
 bool mapping=q[@"cuts"]||q[@"rootKey"]||q[@"divisions"];
 require(!mapping||map.valid(track.length()),@"Invalid slice boundaries or keyboard range");
 require(commitSampler(i,Engine::samplerFields(mapping?&map:nullptr,q[@"choke"]),edit),@"Invalid sampler edit");
}

// The caller resolves the stable ID and checks the document revision.
static void editTrack(NSDictionary *q,unsigned i,HistoryEdit edit={}){
 require(i<engine.voices.size(),@"Unknown track");
 NSString *op=q[@"op"];
 if([op isEqual:@"sampler-preview"]){
  checkFields(q,@[@"slice"]);
  auto &track=*engine.voices[i];
  require(track.sampler&&!track.audioLane&&integerIn(q[@"slice"],0,track.slices.count-1),@"Invalid sampler slice");
  track.sampler->preview([q[@"slice"] unsignedIntValue]);
  return;
 }
 auto selected=engine.current();
 bool notes=roll&&!roll.hidden&&selected&&selected->sampler;
 if([op isEqual:@"track-mix"]){
  Timing timing=transitionTiming(q);
  editMix(q,i,edit);
  [scroll.rows[i] animateMix:timing];
 }else if([op isEqual:@"sampler-set"]||[op isEqual:@"track-rename"]){
  if([op isEqual:@"sampler-set"])editSampler(q,i,edit);
  else{
   checkFields(q,@[@"name"]);
   NSString *name=q[@"name"];
   require([name isKindOfClass:NSString.class]&&
           [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length,
           @"Provide a nonempty track name");
   renameTrack(i,name,edit);
  }
  if(selected==engine.voices[i]){
   [editorPanel bindSelection];
   presentEditor(notes,false,showingDevices());
  }
 }else{
  if([op isEqual:@"track-remove"]){
   checkFields(q,@[]);
   removeProjectTrack(i,edit);
  }else if([op isEqual:@"track-move"]){
   checkFields(q,@[@"index"]);
   require(integerIn(q[@"index"],0,engine.voices.size()-1),@"Invalid track position");
   reorderTrack(i,[q[@"index"] unsignedIntValue],edit);
   [studio refresh];
  }else require(false,@"Unknown track operation");
  if(notes)presentEditor(true);
 }

}
