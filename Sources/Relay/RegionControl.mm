// A batch drafts only changed lanes. The audio thread sees either the whole
// previous arrangement or the whole next one, including changes to loop length.
static unsigned snapFrame(unsigned f,unsigned grid,NSDictionary *header,unsigned bpm){
 if(!grid)return f;
 BeatClock clock{[header[@"sampleRate"] doubleValue],double(bpm)};
 return std::min(uint64_t([header[@"loopFrames"] unsignedIntValue]),
                 clock.frame(std::llround(clock.tick(f)/grid)*grid));
}
static void applyRegionEdit(NSMutableArray *rows,NSDictionary *edit,NSDictionary *header,unsigned bpm,unsigned grid){
 NSString *action=textField(edit,@"action");
 NSDictionary *fields=@{@"add":@[@"id",@"name",@"startFrame",@"sourceOffsetFrames",@"lengthFrames"],
  @"move":@[@"startFrame"],@"duplicate":@[@"startFrame",@"id"],@"split":@[@"atFrame",@"id"],
  @"trim":@[@"startFrame",@"endFrame"],@"rename":@[@"name"],@"delete":@[]};
 require(fields[action],@"Unknown region action");
 bool add=[action isEqual:@"add"];
 for(NSString *key in edit)
  require([key isEqual:@"action"]||[key isEqual:@"track"]||(!add&&[key isEqual:@"region"])||
          [fields[action] containsObject:key],@"Unexpected region field");
 auto frame=[&](NSString *key)->long long{
  require(integerIn(edit[key],0,[header[@"loopFrames"] unsignedIntValue]),@"Expected a frame inside the arrangement");
  return snapFrame([edit[key] unsignedIntValue],grid,header,bpm);
 };
 NSMutableDictionary *r;
 if(add){
  require(integerIn(edit[@"lengthFrames"],1,UINT32_MAX),@"Provide lengthFrames");
  r=[@{@"startFrame":@(frame(@"startFrame")),@"lengthFrames":edit[@"lengthFrames"],
       @"sourceOffsetFrames":edit[@"sourceOffsetFrames"]?:@0,@"id":edit[@"id"]?:NSUUID.UUID.UUIDString} mutableCopy];
 }else{
  NSUInteger i=[[rows valueForKey:@"id"] indexOfObject:textField(edit,@"region")];
  expect(i!=NSNotFound,@"not_found",@"Unknown region");
  r=[rows[i] mutableCopy];
  long long a=[r[@"startFrame"] longLongValue],b=a+[r[@"lengthFrames"] longLongValue];
  long long offset=[r[@"sourceOffsetFrames"] longLongValue];
  if([action isEqual:@"duplicate"]||[action isEqual:@"split"]){
   r[@"id"]=edit[@"id"]?:NSUUID.UUID.UUIDString;
  }else [rows removeObjectAtIndex:i];
  if([action isEqual:@"delete"])return;
  if([action isEqual:@"split"]){
   long long at=frame(@"atFrame");
   require(a<at&&at<b,@"Split inside a region");
   NSMutableDictionary *left=[rows[i] mutableCopy];left[@"lengthFrames"]=@(at-a);rows[i]=left;
   r[@"startFrame"]=@(at);r[@"lengthFrames"]=@(b-at);r[@"sourceOffsetFrames"]=@(offset+at-a);
  }else if([action isEqual:@"trim"]){
   require(edit[@"startFrame"]||edit[@"endFrame"],@"Provide a trim edge");
   long long start=edit[@"startFrame"]?frame(@"startFrame"):a;
   long long end=edit[@"endFrame"]?frame(@"endFrame"):b;
   require(start<end&&offset+start>=a,@"Trim exceeds source or crosses opposite edge");
   r[@"startFrame"]=@(start);r[@"sourceOffsetFrames"]=@(offset+start-a);r[@"lengthFrames"]=@(end-start);
  }else if([action isEqual:@"rename"])r[@"name"]=textField(edit,@"name");
  else r[@"startFrame"]=@(frame(@"startFrame"));
 }
 if(edit[@"name"])r[@"name"]=edit[@"name"];
 require(regionString(r[@"id"])&&![[rows valueForKey:@"id"] containsObject:r[@"id"]],@"Invalid or duplicate region ID");
 require(rows.count<4096&&integerIn(r[@"sourceOffsetFrames"],0,192000*120),@"Invalid source offset or too many regions");
 [rows addObject:r];
}
static void selectRegion(NSDictionary *selection){
 if(regionSelection==selection||[regionSelection isEqual:selection])return;
 for(TrackStrip *strip in scroll.rows){
  NSString *key=engine.project.tracks[strip.wave.index][@"id"];
  if([key isEqual:selection[@"track"]]||[key isEqual:regionSelection[@"track"]])strip.wave.needsDisplay=YES;
 }
 regionSelection=selection;
}
static void editRegions(NSDictionary *q){
 bool undo=[q[@"op"] isEqual:@"regions-undo"];
 checkFields(q,undo?@[]:@[@"loopFrames",@"gridTicks",@"edits"]);
 auto current=engine.project;
 NSDictionary *header=current.arrangement;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 NSDictionary *previous=regionHistory.lastObject;
 if(undo){
  expect(previous!=nil,@"empty_history",@"No region edit to undo");
  header=previous[@"header"];
  [changes addEntriesFromDictionary:previous[@"changes"]];
 }else{
  if(q[@"loopFrames"])header=@{@"sampleRate":header[@"sampleRate"]?:@(lround(rate)),@"loopFrames":q[@"loopFrames"]};
  require(validArrangement(header),@"Set a valid loopFrames first");
  NSArray *edits=q[@"edits"]?:@[];
  require([edits isKindOfClass:NSArray.class]&&edits.count<=4096&&(edits.count||q[@"loopFrames"]),@"Provide up to 4096 region edits");
  require(!q[@"gridTicks"]||integerIn(q[@"gridTicks"],0,BeatClock::bar*16),@"Invalid gridTicks");
  for(NSDictionary *edit in edits)@autoreleasepool{
   require([edit isKindOfClass:NSDictionary.class],@"Invalid region edit");
   unsigned i=trackIndex(edit);
   require(engine.voices[i]->sampler!=nullptr,@"Regions require a sampler track");
   NSString *key=edit[@"track"];
   if([edit[@"action"] isEqual:@"detach"]){
    require(edit.count==2,@"Detach takes only a track");
    changes[key]=@{@"regions":NSNull.null,@"loopEnabled":@NO};
    continue;
   }
   id draft=changes[key][@"regions"];
   NSMutableArray *rows=draft==NSNull.null?[NSMutableArray array]:draft;
   if(!rows)rows=[current.tracks[i][@"regions"] mutableCopy]?:[NSMutableArray array];
   applyRegionEdit(rows,edit,header,current.bpm,[q[@"gridTicks"] unsignedIntValue]);
   changes[key]=@{@"regions":rows,@"loopEnabled":@NO};
  }
 }
 auto next=[RelayProject read:current.document];
 require(next!=nil,@"Cannot stage region edit");
 next.arrangement=header;
 NSMutableDictionary *inverse=[NSMutableDictionary dictionary];
 std::vector<RegionSchedule> plans(engine.voices.size());
 for(unsigned i=0;i<engine.voices.size();++i){
  auto t=current.tracks[i];NSString *key=t[@"id"];
  if(NSDictionary *patch=changes[key]){
   inverse[key]=@{@"regions":t[@"regions"]?:NSNull.null,@"loopEnabled":t[@"loopEnabled"]?:NSNull.null};
   if(!undo&&patch[@"regions"]!=NSNull.null)
    [patch[@"regions"] sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"startFrame" ascending:YES]]];
   require([next update:i values:patch],@"Invalid region edit");
  }
  plans[i]=compileRegions(next.tracks[i][@"regions"],header,rate,engine.voices[i]->length());
 }
 require(inverse.count==changes.count,@"Region track no longer exists");
 // Prepare every value before claiming a block boundary. Never stop/restart
 // the device for an edit or destroy the old vectors while holding the gate.
 bool playing[32]={};
 for(unsigned i=0;i<plans.size();++i)playing[i]=[next.tracks[i][@"loopEnabled"] boolValue];
 double deadline=CACurrentMediaTime()+.01;
 for(;;){
  RenderAccess::Claim claim(renderAccess);
  if(claim){
   for(unsigned i=0;i<plans.size();++i){
    auto &v=*engine.voices[i];
    std::swap(v.regions,plans[i]);v.playing=playing[i];
   }
   break;
  }
  expect(CACurrentMediaTime()<deadline,@"busy",@"Audio busy. Retry the edit.");
  usleep(50);
 }
 engine.project=next;
 if(undo){
  [regionHistory removeLastObject];
  selectRegion(previous[@"selection"]);
 }else{
  NSMutableDictionary *entry=[@{@"changes":inverse} mutableCopy];
  if(current.arrangement)entry[@"header"]=current.arrangement;
  if(regionSelection)entry[@"selection"]=regionSelection;
  if(!regionHistory)regionHistory=[NSMutableArray array];
  if(regionHistory.count>=32)[regionHistory removeObjectAtIndex:0];
  [regionHistory addObject:entry];
 }
 if(regionSelection){
  NSUInteger i=[[next.tracks valueForKey:@"id"] indexOfObject:regionSelection[@"track"]];
  if(i==NSNotFound||![[next.tracks[i][@"regions"] valueForKey:@"id"] containsObject:regionSelection[@"region"]])regionSelection=nil;
 }
 for(unsigned i=0;i<plans.size();++i){
  if(changes[next.tracks[i][@"id"]]||![header isEqual:current.arrangement]){
   ++engine.voices[i]->laneRevision;
   [scroll.rows[i] syncMix];
   [scroll.rows[i] wave].needsDisplay=YES;
  }
 }
 changed(undo?@"Undid region edit":@"Updated audio regions");
}
