// Keep a row and pinned media only on the side of the cursor where that
// track is absent. A restored track gets a fresh MIDI endpoint and AU.
static void removeProjectTrack(unsigned index,HistoryEdit edit);

// A first audio placement can create the document clock and a populated
// track together. Replay both changes in the same graph publication.
static void insertProjectTrack(NSDictionary *row,std::unique_ptr<Track> track,HistoryEdit edit,NSDictionary *initialClock=nil){
 NSMutableDictionary *inverse=[@{@"track":row[@"id"],@"selected":engine.project.selected} mutableCopy];
 if(initialClock)inverse[@"initialClock"]=initialClock;
 if(edit.entry||initialClock)
  engine.restoreTrack(row,edit.entry?[edit.entry[@"index"] unsignedIntValue]:engine.voices.size(),
                      edit.entry[@"selected"]?:row[@"id"],std::move(track),initialClock);
 else engine.appendTrack(row,std::move(track));
 history.commit(edit,@"track",inverse,@"Added track",[](HistoryEdit e){
  removeProjectTrack(trackIndex(e.entry),e);
 });
 [studio refresh];
}

static void restoreSource(HistoryEdit edit){
 NSDictionary *row=edit.entry[@"row"];
 RegionAsset *primary=edit.entry[@"primary"];
 require(primary!=nil||![row[@"kind"] isEqual:@"sample"],@"Missing track audio");
 auto track=engine.prepareTrack(row,nullptr,rate,primary);
 NSDictionary *clock=edit.entry[@"initialClock"];
 if(primary)track->regions=compileRegions(row[@"regions"],clock?:engine.project.arrangement,rate,track->length(),edit.entry[@"sources"]);
 insertProjectTrack(row,std::move(track),edit,clock);
}

static void restoreInstrument(HistoryEdit edit,MediaCompletion done){
 const auto revision=documentRevision;
 const double sampleRate=rate;
 NSDictionary *arrangement=edit.entry[@"initialClock"]?:engine.project.arrangement;
 struct Pending { NSDictionary *row=nil; std::unique_ptr<Track> track; };
 loadMedia<Pending>(@"Restoring instrument…",^(Pending &job){
  job.row=[NSPropertyListSerialization propertyListWithData:edit.entry[@"archive"] options:0 format:nil error:nil];
  require([job.row isKindOfClass:NSDictionary.class],@"Invalid archived instrument");
  RegionAsset *primary=edit.entry[@"primary"];
  job.track=engine.prepareTrack(job.row,nullptr,sampleRate,primary);
  if(primary)job.track->regions=compileRegions(job.row[@"regions"],arrangement,sampleRate,job.track->length(),edit.entry[@"sources"]);
 },^(Pending &job){
  checkRevision(revision);
  insertProjectTrack(job.row,std::move(job.track),edit,edit.entry[@"initialClock"]);
 },done);
}

static void removeProjectTrack(unsigned index,HistoryEdit edit){
 require(!recording||!trackArmed(index),@"Finish or discard this track’s take before removing it");
 auto &voice=*engine.voices[index];
 if(voice.isReturn){
  NSString *target=engine.project.tracks[index][@"id"];
  for(NSDictionary *source in engine.project.tracks)
   require(!source[@"sends"][target],@"Disconnect sends to this return before removing it");
 }
 NSDictionary *row=engine.trackDocument(index);
 NSMutableDictionary *inverse=[@{@"index":@(index),@"selected":engine.project.selected} mutableCopy];
 NSData *archive=nil;
 NSMutableArray *assets=[NSMutableArray array];
 bool instrument=[row[@"kind"] isEqual:@"instrument"];
 HistoryReplay replay=restoreInstrument;
 if(!instrument){
  replay=restoreSource;
  inverse[@"row"]=row;
 }
 if(voice.sampler){
  inverse[@"primary"]=voice.primary;
  [assets addObject:voice.primary];
  if(voice.regions.sources){
   inverse[@"sources"]=voice.regions.sources;
   [assets addObjectsFromArray:voice.regions.sources.allValues];
  }
 }
 if(row[@"inserts"]||instrument){
  replay=restoreInstrument;[inverse removeObjectForKey:@"row"];
  // Serialize once before removal. A component may return mutable ClassInfo.
  // Charge the actual retained size and release all live plug-in objects.
  require(!instrument||[row[@"state"] isKindOfClass:NSDictionary.class],@"Invalid instrument snapshot");
  archive=[NSPropertyListSerialization dataWithPropertyList:row format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  require(archive.length,@"Cannot retain instrument snapshot");
  inverse[@"archive"]=archive;
 }
 inverse[@"initialClock"]=edit.entry[@"initialClock"];
 engine.removeTrack(index,edit.entry[@"selected"],inverse[@"initialClock"]!=nil);
 regionSelection=nil;clipCue={};clearRange();
 history.commit(edit,@"track",inverse,@"Removed track",replay,assets,archive.length);
 [studio refresh];
}
