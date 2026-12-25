// Keep a row and pinned media only on the side of the cursor where that
// track is absent. A restored track gets a fresh MIDI endpoint and AU.
static void removeProjectTrack(unsigned index,HistoryEdit edit);

static void insertProjectTrack(NSDictionary *row,std::unique_ptr<Track> track,HistoryEdit edit){
 auto inverse=@{@"track":row[@"id"],@"selected":engine.project.selected};
 if(edit.entry)
  engine.restoreTrack(row,[edit.entry[@"index"] unsignedIntValue],edit.entry[@"selected"],std::move(track));
 else engine.appendTrack(row,std::move(track));
 history.commit(edit,@"track",inverse,@"Added track",[](HistoryEdit e){
  removeProjectTrack(trackIndex(e.entry),e);
 });
 [studio refresh];
}

static void restoreSource(HistoryEdit edit){
 NSDictionary *row=edit.entry[@"row"];
 RegionAsset *primary=edit.entry[@"primary"];
 require(primary!=nil||[row[@"kind"] isEqual:@"return"],@"Missing track audio");
 auto track=engine.prepareTrack(row,nullptr,rate,primary);
 if(primary)track->regions=compileRegions(row[@"regions"],engine.project.arrangement,rate,track->length(),edit.entry[@"sources"]);
 insertProjectTrack(row,std::move(track),edit);
}

static void restoreInstrument(HistoryEdit edit,MediaCompletion done){
 const auto revision=documentRevision;
 const double sampleRate=rate;
 NSDictionary *arrangement=engine.project.arrangement;
 struct Pending { NSDictionary *row=nil; std::unique_ptr<Track> track; };
 loadMedia<Pending>(@"Restoring instrument…",^(Pending &job){
  job.row=[NSPropertyListSerialization propertyListWithData:edit.entry[@"archive"] options:0 format:nil error:nil];
  require([job.row isKindOfClass:NSDictionary.class],@"Invalid archived instrument");
  RegionAsset *primary=edit.entry[@"primary"];
  job.track=engine.prepareTrack(job.row,nullptr,sampleRate,primary);
  if(primary)job.track->regions=compileRegions(job.row[@"regions"],arrangement,sampleRate,job.track->length(),edit.entry[@"sources"]);
 },^(Pending &job){
  checkRevision(revision);
  insertProjectTrack(job.row,std::move(job.track),edit);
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
 HistoryReplay replay=restoreInstrument;
 if(voice.sampler||voice.isReturn){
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
 if(row[@"inserts"]||(!voice.sampler&&!voice.isReturn)){
  replay=restoreInstrument;[inverse removeObjectForKey:@"row"];
  // Serialize once before removal. A component may return mutable ClassInfo.
  // Charge the actual retained size and release all live plug-in objects.
  require(voice.sampler||voice.isReturn||[row[@"state"] isKindOfClass:NSDictionary.class],@"Invalid instrument snapshot");
  archive=[NSPropertyListSerialization dataWithPropertyList:row format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  require(archive.length,@"Cannot retain instrument snapshot");
  inverse[@"archive"]=archive;
 }
 engine.removeTrack(index,edit.entry[@"selected"]);
 if(!isRecording())clearAudition();
 regionSelection=nil;clipCue={};clearRange();
 history.commit(edit,@"track",inverse,@"Removed track",replay,assets,archive.length);
 [studio refresh];
}
