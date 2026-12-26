// Validate and prepare all replacement schedules before a single publication.
// Only clipboard edits can change the set of referenced audio assets. Their
// inverse owns the previous media so undo never needs file system access.
static void commitRange(NSDictionary *changes,HistoryEdit edit={},bool take=false,NSDictionary *media=nil){
 if(edit.entry){
  changes=media?edit.entry[@"changes"]:edit.entry;
  if(media)media=edit.entry[@"media"];
 }
 NSMutableDictionary *previous=[NSMutableDictionary dictionary];
 NSMutableArray *assets=[NSMutableArray array];
 require([changes isKindOfClass:NSDictionary.class]&&changes.count&&changes.count<=engine.voices.size(),
         @"Expected changed arrangement tracks");
 struct Lane {
  unsigned index;
  Track *track;
  bool replaceAudio=false;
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
  if(!media&&!take&&patch[@"clip"])require(hasMidi(before[@"clip"])&&[patch[@"clip"] isKindOfClass:NSDictionary.class]&&
       hasMidi(patch[@"clip"]),@"Range edits require MIDI placements");
  if(!media&&patch[@"regions"])require(before[@"regions"]&&[patch[@"regions"] isKindOfClass:NSArray.class],
       @"Range edits require an audio region lane");
  auto &lane=lanes.emplace_back();
  require([next update:i values:patch preparedClip:&lane.midi],@"Invalid arrangement change");
  inverse[key]=[before dictionaryWithValuesForKeys:patch.allKeys];
  lane.index=i;lane.track=engine.voices[i];
  NSDictionary *row=next.tracks[i];
  if(patch[@"regions"]){
   auto &current=lane.track->regions;
   lane.replaceAudio=true;
   RegionSources *available=media[key]?:current.sources;
   lane.audio=compileRegions(row[@"regions"],next.arrangement,rate,lane.track->length(),available);
   if(media&&current.sources){
    // Unchanged files stay pinned by the new schedule. Charge history
    // only for the assets it actually has to keep alive for restoration.
    for(NSString *path in current.sources)if(!lane.audio.sources[path]){
     previous[key]=current.sources;
     [assets addObject:current.sources[path]];
    }
   }
   // Duplication cannot add or orphan a file. The live schedule pins every
   // referenced asset in either direction, so history only stores metadata.
   if(!media)require(lane.audio.active&&current.active&&lane.audio.sources.count==current.sources.count,
           @"Range edits cannot change the loop or source set");
  }
  if(lane.midi)lane.revision=NSUUID.UUID.UUIDString;
 }
 require(lanes.size()==changes.count,@"Range track no longer exists");
 // Only vector swaps and Rust ownership exchanges run inside the claim.
 // Both sets of retired schedules remain owned by lanes until after release.
 publishArrangement([&]() noexcept {
  for(auto &lane:lanes){
   if(lane.replaceAudio)std::swap(lane.track->regions,lane.audio);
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
   if(track.editingClip&&![[midiLaneForTrack(row)[@"placements"] valueForKey:@"id"] containsObject:track.editingClip])
    track.editingClip=nil;
   if(engine.current()==&track)[roll bind];
  }
  if(lane.replaceAudio&&[regionSelection[@"track"] isEqual:row[@"id"]]&&
     ![[row[@"regions"] valueForKey:@"id"] containsObject:regionSelection[@"region"]])regionSelection=nil;
  [scroll.rows[lane.index] wave].needsDisplay=YES;
 }
 if(clipCue.track&&changes[clipCue.track]&&!clipCue.frame())clipCue={};
 if(selectedClips.count)clearRange();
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
 else if(media){
  auto entry=@{@"changes":inverse,@"media":previous};
  history.commit(edit,@"range",entry,@"Edited arrangement",[](HistoryEdit e){commitRange(nil,e,false,@{});},assets);
 }
 else history.commit(edit,@"range",inverse,@"Duplicated arrangement range",[](HistoryEdit e){commitRange(nil,e);});
}
