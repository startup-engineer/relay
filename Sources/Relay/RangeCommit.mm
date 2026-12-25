// Atomic publication shared by range duplication and MIDI recording. Both planners and
// history both provide replacements for existing lanes. No selection or
// command state is needed to apply or reverse the transaction.
static void commitRange(NSDictionary *changes,HistoryEdit edit={},bool take=false){
 if(edit.entry)changes=edit.entry;
 require([changes isKindOfClass:NSDictionary.class]&&changes.count&&changes.count<=engine.voices.size(),
         @"Expected changed arrangement tracks");
 struct Lane {
  unsigned index;
  Track *track;
  RegionSchedule audio;
  PreparedClip midi;
  NSString *revision=nil;
 };
 std::vector<Lane> lanes;
 lanes.reserve(changes.count);
 RelayProject *next=[engine.project draft];
 NSMutableDictionary *inverse=[NSMutableDictionary dictionary];
 for(unsigned i=0;i<engine.voices.size();++i){
  NSDictionary *before=engine.project.tracks[i];
  NSString *key=before[@"id"];
  NSDictionary *patch=changes[key];
  if(!patch)continue;
  require([patch isKindOfClass:NSDictionary.class]&&patch.count,@"Expected a non-empty range patch");
  for(NSString *field in patch)
   require([field isEqual:@"regions"]||[field isEqual:@"clip"],@"Invalid range field");
  if(!take&&patch[@"clip"])require(before[@"clip"][@"placements"]&&[patch[@"clip"] isKindOfClass:NSDictionary.class]&&
       patch[@"clip"][@"placements"],@"Range edits require MIDI placements");
  if(patch[@"regions"])require(before[@"regions"]&&[patch[@"regions"] isKindOfClass:NSArray.class],
       @"Range edits require an audio region lane");
  Clip schedule;
  require([next update:i values:patch preparedClip:&schedule],@"Invalid arrangement change");
  inverse[key]=[before dictionaryWithValuesForKeys:patch.allKeys];
  auto &lane=lanes.emplace_back();
  lane.index=i;lane.track=engine.voices[i];
  NSDictionary *row=next.tracks[i];
  if(patch[@"regions"]){
   auto &current=lane.track->regions;
   lane.audio=compileRegions(row[@"regions"],next.arrangement,rate,lane.track->length(),current.sources);
   // Duplication cannot add or orphan a file. The live schedule pins every
   // referenced asset in either direction, so history only stores metadata.
   require(lane.audio.loop&&lane.audio.loop==current.loop&&lane.audio.sources.count==current.sources.count,
           @"Range edits cannot change the loop or source set");
  }
  if(patch[@"clip"]){
   lane.midi=schedule.prepare();
   require(lane.midi!=nullptr,@"Could not prepare MIDI placement schedule");
   lane.revision=NSUUID.UUID.UUIDString;
  }
 }
 require(lanes.size()==changes.count,@"Range track no longer exists");
 // Only vector swaps and Rust ownership exchanges run inside the claim.
 // Both sets of retired schedules remain owned by lanes until after release.
 publishArrangement([&]() noexcept {
  for(auto &lane:lanes){
   if(lane.audio.loop)lane.track->regions.spans.swap(lane.audio.spans);
   if(lane.midi)lane.track->player.publishPrepared(lane.midi);
  }
 });
 engine.project=next;
 for(auto &lane:lanes){
  auto &track=*lane.track;
  ++track.laneRevision;
  NSDictionary *row=next.tracks[lane.index];
  if(lane.midi){
   track.revision=lane.revision;
   if(track.editingClip&&![[row[@"clip"][@"placements"] valueForKey:@"id"] containsObject:track.editingClip])
    track.editingClip=nil;
   if(engine.current()==&track)[roll bind];
  }
  if(lane.audio.loop&&[regionSelection[@"track"] isEqual:row[@"id"]]&&
     ![[row[@"regions"] valueForKey:@"id"] containsObject:regionSelection[@"region"]])regionSelection=nil;
  [scroll.rows[lane.index] wave].needsDisplay=YES;
 }
 if(clipCue.track&&changes[clipCue.track]&&!clipCue.frame())clipCue={};
 if(take){
  size_t bytes=0;
  for(NSDictionary *patch in inverse.allValues){
   NSDictionary *clip=patch[@"clip"];
   if([clip isKindOfClass:NSDictionary.class]){
    bytes+=256*[clip[@"notes"] count];
    for(NSDictionary *part in clip[@"placements"])bytes+=512+256*[part[@"notes"] count];
   }
  }
  history.commit(edit,@"midi",inverse,@"Recorded MIDI take",[](HistoryEdit e){commitRange(nil,e,true);},nil,bytes);
 }
 else history.commit(edit,@"range",inverse,@"Duplicated arrangement range",[](HistoryEdit e){commitRange(nil,e);});
}
