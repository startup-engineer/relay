// A batch drafts only changed lanes. The audio thread sees either the whole
// previous arrangement or the whole next one.
static unsigned snapFrame(unsigned f,unsigned grid,NSDictionary *header,unsigned bpm){
 if(!grid)return f;
 BeatClock clock{[header[@"sampleRate"] doubleValue],double(bpm)};
 return std::min(uint64_t(frameLimit(header)),
                 clock.frame(std::llround(clock.tick(f)/grid)*grid));
}
static void applyRegionEdit(NSMutableArray *rows,NSDictionary *edit,NSDictionary *header,unsigned bpm,unsigned grid){
 NSString *action=textField(edit,@"action");
 NSDictionary *fields=@{@"add":@[@"source",@"id",@"name",@"startFrame",@"sourceOffsetFrames",@"lengthFrames"],
  @"repeat":@[@"enabled",@"lengthFrames"],@"move":@[@"startFrame"],@"duplicate":@[@"startFrame",@"id"],@"split":@[@"atFrame",@"id"],
  @"trim":@[@"startFrame",@"endFrame"],@"rename":@[@"name"],@"delete":@[]};
 require(fields[action],@"Unknown region action");
 bool add=[action isEqual:@"add"];
 for(NSString *key in edit)
  require([key isEqual:@"action"]||[key isEqual:@"track"]||(!add&&[key isEqual:@"region"])||
          [fields[action] containsObject:key],@"Unexpected region field");
 auto frame=[&](NSString *key)->long long{
  require(integerIn(edit[key],0,frameLimit(header)),@"Expected a frame inside the arrangement");
  return snapFrame([edit[key] unsignedIntValue],grid,header,bpm);
 };
 NSMutableDictionary *r;
 if(add){
  require(integerIn(edit[@"lengthFrames"],1,UINT32_MAX),@"Provide lengthFrames");
  r=[@{@"startFrame":@(frame(@"startFrame")),@"lengthFrames":edit[@"lengthFrames"],
       @"sourceOffsetFrames":edit[@"sourceOffsetFrames"]?:@0,@"id":edit[@"id"]?:NSUUID.UUID.UUIDString} mutableCopy];
  if(edit[@"source"])r[@"source"]=textField(edit,@"source");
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
   r[@"startFrame"]=@(at);r[@"lengthFrames"]=@(b-at);shiftRegionSource(r,at-a);
  }else if([action isEqual:@"trim"]){
   require(edit[@"startFrame"]||edit[@"endFrame"],@"Provide a trim edge");
   long long start=edit[@"startFrame"]?frame(@"startFrame"):a;
   long long end=edit[@"endFrame"]?frame(@"endFrame"):b;
   require(start<end&&(r[@"repeatFrames"]||offset+start>=a),@"Trim exceeds source or crosses opposite edge");
   r[@"startFrame"]=@(start);shiftRegionSource(r,start-a);r[@"lengthFrames"]=@(end-start);
  }else if([action isEqual:@"repeat"]){
   require(clipFlag(edit[@"enabled"]),@"Expected boolean enabled");
   if([edit[@"enabled"] boolValue]){
    if(!r[@"repeatFrames"])r[@"repeatFrames"]=r[@"lengthFrames"];
    if(edit[@"lengthFrames"])r[@"lengthFrames"]=edit[@"lengthFrames"];
   }else{
    require(r[@"repeatFrames"]&&!edit[@"lengthFrames"],@"Choose an active repeat");
    unsigned phase=[r[@"phaseFrames"] unsignedIntValue];
    r[@"sourceOffsetFrames"]=@(offset+phase);
    r[@"lengthFrames"]=@(std::min([r[@"lengthFrames"] unsignedIntValue],[r[@"repeatFrames"] unsignedIntValue]-phase));
    [r removeObjectForKey:@"repeatFrames"];[r removeObjectForKey:@"phaseFrames"];
   }
  }else if([action isEqual:@"rename"])r[@"name"]=textField(edit,@"name");
  else r[@"startFrame"]=@(frame(@"startFrame"));
 }
 if(edit[@"name"])r[@"name"]=edit[@"name"];
 require(regionString(r[@"id"])&&![[rows valueForKey:@"id"] containsObject:r[@"id"]],@"Invalid or duplicate region ID");
 require(rows.count<4096&&integerIn(r[@"sourceOffsetFrames"],0,[header[@"sampleRate"] unsignedIntValue]*MediaLimits::arrangementSeconds),@"Invalid source offset or too many regions");
 [rows addObject:r];
}
static void selectRegion(NSDictionary *selection){
 clearRange();selectionToken=NSUUID.UUID.UUIDString;
 clipCue=selection?ClipCue{ClipCue::Region,selection[@"track"],selection[@"region"]}:ClipCue{};
 if(regionSelection==selection||[regionSelection isEqual:selection])return;
 for(TrackStrip *strip in scroll.rows){
  NSString *key=engine.project.tracks[strip.wave.index][@"id"];
  if([key isEqual:selection[@"track"]]||[key isEqual:regionSelection[@"track"]])strip.wave.needsDisplay=YES;
 }
 regionSelection=selection;
}
static void commitRegions(NSDictionary *header,NSDictionary *changes,HistoryEdit context,RegionSources *staged,unsigned tempo=0);
static void editRegions(NSDictionary *q,HistoryEdit context={},RegionSources *staged=nil,NSDictionary *initial=nil){
 if(!context.entry)checkFields(q,@[@"loopFrames",@"gridTicks",@"edits"]);
 auto current=engine.project;
 NSDictionary *header=current.arrangement?:initial;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 NSDictionary *previous=context.entry;
 if(previous){
  header=previous[@"header"];
  [changes addEntriesFromDictionary:previous[@"changes"]];
 }else{
  if(!header)header=linearArrangement(lround(rate));
  // Older agents send a period with their first batch. It is never a boundary.
  require(!q[@"loopFrames"]||integerIn(q[@"loopFrames"],1,frameLimit(header)),@"Invalid legacy period");
  NSArray *edits=q[@"edits"]?:@[];
  require([edits isKindOfClass:NSArray.class]&&edits.count<=4096&&edits.count,@"Provide up to 4096 region edits");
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
 commitRegions(header,changes,context,staged);
}

// Interactive edits, recorded media and history share a single validation,
// publication and inverse-capture boundary.
static void commitRegions(NSDictionary *header,NSDictionary *changes,HistoryEdit context,RegionSources *staged,unsigned tempo){
 auto current=engine.project;
 NSDictionary *previous=context.entry;
 auto next=[RelayProject read:current.document];
 require(next!=nil,@"Cannot stage region edit");
 next.arrangement=header;
 if(previous[@"warpTempo"])tempo=[previous[@"warpTempo"] unsignedIntValue];
 if(tempo)next.bpm=tempo;
 NSMutableDictionary *inverse=[NSMutableDictionary dictionary];
 NSMutableDictionary *inverseSources=[NSMutableDictionary dictionary];
 bool recompile[32]={};
 std::vector<RegionSchedule> plans(engine.voices.size());
 for(unsigned i=0;i<engine.voices.size();++i){
  auto t=current.tracks[i];NSString *key=t[@"id"];
  if(!changes[key]&&[header isEqual:current.arrangement])continue;
  recompile[i]=true;
  RegionSources *available=engine.voices[i]->regions.sources;
  if(NSDictionary *patch=changes[key]){
   if(available)inverseSources[key]=available;
   if(previous)available=previous[@"media"][key];
   else if(staged){
    NSMutableDictionary *merged=[available mutableCopy]?:[NSMutableDictionary dictionary];
    [merged addEntriesFromDictionary:staged];
    available=merged;
   }
   inverse[key]=@{@"regions":t[@"regions"]?:NSNull.null,@"loopEnabled":t[@"loopEnabled"]?:NSNull.null};
   if(!previous&&patch[@"regions"]!=NSNull.null)
    [patch[@"regions"] sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"startFrame" ascending:YES]]];
   require([next update:i values:patch],@"Invalid region edit");
  }
  plans[i]=compileRegions(next.tracks[i][@"regions"],header,rate,engine.voices[i]->length(),available);
 }
 require(inverse.count==changes.count,@"Region track no longer exists");
 // Prepare every value before claiming a block boundary. Never stop/restart
 // the device for an edit or destroy the old vectors while holding the gate.
 bool playing[32]={};
 for(unsigned i=0;i<plans.size();++i)playing[i]=[next.tracks[i][@"loopEnabled"] boolValue];
 publishArrangement([&]{
  if(tempo)engine.transport.setTempo(tempo);
  for(unsigned i=0;i<plans.size();++i){
   if(!recompile[i])continue;
   auto &v=*engine.voices[i];
   std::swap(v.regions,plans[i]);v.playing=playing[i];
  }
 });
 engine.project=next;
 NSMutableDictionary *entry=[@{@"changes":inverse} mutableCopy];
 if(tempo){
  entry[@"warpTempo"]=@(current.bpm);
  rebindLoopTempo();
  [roll bind];
 }
 if(inverseSources.count)entry[@"media"]=inverseSources;
 if(current.arrangement)entry[@"header"]=current.arrangement;
 if(regionSelection)entry[@"selection"]=regionSelection;
 if(previous)selectRegion(previous[@"selection"]);
 if(regionSelection){
  NSUInteger i=[[next.tracks valueForKey:@"id"] indexOfObject:regionSelection[@"track"]];
  if(i==NSNotFound||![[next.tracks[i][@"regions"] valueForKey:@"id"] containsObject:regionSelection[@"region"]])selectRegion(nil);
 }
 for(unsigned i=0;i<plans.size();++i){
  if(recompile[i]){
   ++engine.voices[i]->laneRevision;
   [scroll.rows[i] syncMix];
   [scroll.rows[i] wave].needsDisplay=YES;
  }
 }
 NSMutableArray *assets=[NSMutableArray array];
 for(RegionSources *sources in inverseSources.allValues)[assets addObjectsFromArray:sources.allValues];
 if(selectedClips.count)clearRange();
 history.commit(context,tempo?@"tempo":@"regions",entry,tempo?@"Updated tempo and warped audio":@"Updated audio regions",[](HistoryEdit e){editRegions(nil,e);},assets);
}

// A placement is an ordinary add with a prepared asset. Decoding never
// touches the live graph. Intervening desktop edits invalidate the request.
static void placeRegion(NSDictionary *q,MediaCompletion done,NSString *client=nil){
 bool create=[q[@"op"] isEqual:@"regions-place-new"];
 if(create)require(!q[@"track"]&&engine.voices.size()<32,@"Insert a track within the 32-track limit");
 unsigned i=create?0:trackIndex(q);
 require(create||engine.voices[i]->sampler!=nullptr,@"Regions require a sampler track");
 NSString *path=textField(q,@"path");
 require(path.isAbsolutePath,@"Provide an absolute audio file path");
 NSDictionary *header=engine.project.arrangement;
 double deviceRate=rate;
 unsigned hz=header?[header[@"sampleRate"] unsignedIntValue]:lround(deviceRate);
 unsigned limit=hz*MediaLimits::arrangementSeconds;
 require(integerIn(q[@"startFrame"],0,limit-1)&&integerIn(q[@"sourceOffsetFrames"]?:@0,0,hz*MediaLimits::arrangementSeconds)&&
         integerIn(q[@"lengthFrames"]?:@1,1,limit),@"Invalid placement coordinates");
 unsigned start=[q[@"startFrame"] unsignedIntValue],offset=[q[@"sourceOffsetFrames"] unsignedIntValue];
 NSDictionary *track=create?nil:engine.project.tracks[i];
 unsigned end=limit;
 for(NSDictionary *region in track[@"regions"]){
  unsigned at=[region[@"startFrame"] unsignedIntValue];
  if(at>=start){end=at;break;}
  require(start>=at+[region[@"lengthFrames"] unsignedIntValue],@"Placement overlaps another region");
 }
 require(end>start&&[q[@"lengthFrames"] unsignedIntValue]<=end-start,@"Region does not fit in the gap");
 uint64_t revision=documentRevision;
 unsigned primary=[track[@"source"] isEqual:path]?engine.voices[i]->length():0;
 RegionAsset *existing=nil;
 if(!primary)for(unsigned j=0;j<engine.voices.size()&&!existing;++j)existing=engine.voices[j]->regions.sources[path];
 struct Placement {RegionAsset *asset=nil;};
 loadMedia<Placement>(@"Loading audio…",^(Placement &job){
  if(primary)return;
  job.asset=existing?:decodeRegionSource(path,deviceRate);
 },^(Placement &job){
  checkRevision(revision);
  unsigned frames=regionFrame(primary?:job.asset->sample.frames(),deviceRate,hz);
  require(offset<frames,@"Offset exceeds source audio");
  NSNumber *length=q[@"lengthFrames"]?:@(std::min(frames-offset,end-start));
  NSString *name=q[@"name"]?:path.lastPathComponent.stringByDeletingPathExtension;
  NSMutableDictionary *row=create?arrangementTrackRow(false,name):nil;
  NSMutableDictionary *edit=[@{@"action":@"add",@"track":create?row[@"id"]:q[@"track"],@"startFrame":@(start),
    @"sourceOffsetFrames":@(offset),@"lengthFrames":length,
    @"name":name} mutableCopy];
  if(q[@"id"])edit[@"id"]=q[@"id"];
  if(job.asset)edit[@"source"]=path;
  RegionSources *sources=job.asset?@{path:job.asset}:nil;
  NSDictionary *clock=header?:linearArrangement(hz);
  if(create){
   NSMutableArray *regions=[NSMutableArray array];
   applyRegionEdit(regions,edit,clock,engine.project.bpm,0);
   row[@"regions"]=regions;
   auto voice=engine.prepareTrack(row);
   voice->regions=compileRegions(regions,clock,rate,0,sources);
   insertProjectTrack(row,std::move(voice),{client},header?nil:clock);
  }else editRegions(@{@"op":@"regions-edit",@"edits":@[edit]},{client},sources,clock);
 },done);
}
