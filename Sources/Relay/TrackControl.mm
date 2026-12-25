// Desktop actions and agent edits share the same loop and transport behavior.
static void applyMix(unsigned i,NSDictionary *values){
 bool loopChanged=values[@"loopEnabled"]&&[values[@"loopEnabled"] boolValue]!=engine.voices[i]->playing;
 engine.setMix(i,values);
 if(loopChanged)history.loopChanged(engine.project.tracks[i][@"id"]);
 if([values[@"loopEnabled"] boolValue])requestTransport(RelayKey::Play);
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
static void editMix(NSDictionary *q,unsigned i){
 checkFields(q,@[@"gain",@"pan",@"mute",@"solo",@"loop",@"duration",@"beats",@"ease"]);
 auto &track=*engine.voices[i];
 require(q[@"gain"]||q[@"pan"]||q[@"mute"]||q[@"solo"]||q[@"loop"],@"Provide a mixer change");
 if(q[@"gain"])require(trackNumberIn(q[@"gain"],0,1),@"Gain must be 0–1");
 if(q[@"pan"])require(trackNumberIn(q[@"pan"],-1,1),@"Pan must be −1 to 1");
 for(NSString *key in @[@"mute",@"solo",@"loop"])
  if(q[key])require(clipFlag(q[key]),@"Mute, solo and loop require booleans");
 if([q[@"loop"] boolValue])require(!track.regions.loop,@"Remove region mode before enabling the source loop");
 if(q[@"loop"])require(track.sampler!=nullptr,@"Loop requires a sampler track");

 NSMutableDictionary *values=[NSMutableDictionary dictionary];
 for(NSString *key in @[@"gain",@"pan",@"mute",@"solo"])if(q[key])values[key]=q[key];
 if(q[@"loop"])values[@"loopEnabled"]=q[@"loop"];
 applyMix(i,values);
}

static void editSampler(NSDictionary *q,unsigned i){
 auto &track=*engine.voices[i];
 require(track.sampler!=nullptr,@"Select a sampler track");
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
 if(q[@"cuts"]||q[@"rootKey"]||q[@"divisions"])
  require(commitSlices(i,map,q[@"choke"]),@"Invalid slice boundaries or keyboard range");
 else require(engine.setSampler(i,nullptr,q[@"choke"]),@"Invalid choke edit");
}

// The caller resolves the stable ID and checks the document revision.
static void editTrack(NSDictionary *q,unsigned i){
 require(i<engine.voices.size(),@"Unknown track");
 NSString *op=q[@"op"];
 if([op isEqual:@"sampler-preview"]){
  checkFields(q,@[@"slice"]);
  auto &track=*engine.voices[i];
  require(track.sampler&&integerIn(q[@"slice"],0,track.slices.count-1),@"Invalid sampler slice");
  track.sampler->preview([q[@"slice"] unsignedIntValue]);
  return;
 }
 auto selected=engine.current();
 bool notes=roll&&!roll.hidden&&selected&&selected->sampler;
 if([op isEqual:@"track-mix"]){
  Timing timing=transitionTiming(q);
  editMix(q,i);
  [scroll.rows[i] animateMix:timing];
 }else if([op isEqual:@"sampler-set"]||[op isEqual:@"track-rename"]){
  if([op isEqual:@"sampler-set"])editSampler(q,i);
  else{
   checkFields(q,@[@"name"]);
   NSString *name=q[@"name"];
   require([name isKindOfClass:NSString.class]&&
           [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length,
           @"Provide a nonempty track name");
   engine.updateTrack(i,@{@"name":name});
   [scroll.rows[i] showName:name];
  }
  if(selected==engine.voices[i]){
   [editorPanel bindSelection];
   presentEditor(notes);
  }
 }else{
  if([op isEqual:@"track-remove"]){
   checkFields(q,@[]);
   engine.removeTrack(i);history.reset();regionSelection=nil;
  }else if([op isEqual:@"track-move"]){
   checkFields(q,@[@"index"]);
   require(integerIn(q[@"index"],0,engine.voices.size()-1),@"Invalid track position");
   engine.moveTrack(i,[q[@"index"] unsignedIntValue]);
  }else require(false,@"Unknown track operation");
  [studio refresh];
  if(notes)presentEditor(true);
 }
 changed(@"Agent   /   Updated track");
}
