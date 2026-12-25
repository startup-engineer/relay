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

static void restoreSample(HistoryEdit edit){
 NSDictionary *row=edit.entry[@"row"];
 RegionAsset *primary=edit.entry[@"primary"];
 require(primary!=nil,@"Missing track audio");
 auto track=engine.prepareTrack(row,nullptr,rate,primary);
 track->regions=compileRegions(row[@"regions"],engine.project.arrangement,rate,track->length(),edit.entry[@"sources"]);
 insertProjectTrack(row,std::move(track),edit);
}

static void restoreInstrument(HistoryEdit edit,MediaCompletion done){
 const auto revision=documentRevision;
 const double sampleRate=rate;
 NSDictionary *row=edit.entry[@"row"];
 using Pending=std::unique_ptr<Track>;
 loadMedia<Pending>(@"Restoring instrument…",^(Pending &track){
  track=engine.prepareTrack(row,nullptr,sampleRate);
 },^(Pending &track){
  checkRevision(revision);
  insertProjectTrack(row,std::move(track),edit);
 },done);
}

static void removeProjectTrack(unsigned index,HistoryEdit edit){
 auto &voice=*engine.voices[index];
 NSDictionary *row=engine.trackDocument(index);
 if(!voice.sampler){
  // A component can hand back mutable ClassInfo. Detach before disposal
  // and reject malformed state while the original device is still live.
  require([row[@"state"] isKindOfClass:NSDictionary.class],@"Invalid instrument snapshot");
  row=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)row,kCFPropertyListImmutable));
  require(row!=nil,@"Cannot retain instrument snapshot");
 }
 NSMutableDictionary *inverse=[@{@"row":row,@"index":@(index),@"selected":engine.project.selected} mutableCopy];
 NSMutableArray *assets=[NSMutableArray array];
 HistoryReplay replay=restoreInstrument;
 if(voice.sampler){
  replay=restoreSample;
  inverse[@"primary"]=voice.primary;
  [assets addObject:voice.primary];
  if(voice.regions.sources){
   inverse[@"sources"]=voice.regions.sources;
   [assets addObjectsFromArray:voice.regions.sources.allValues];
  }
 }
 engine.removeTrack(index,edit.entry[@"selected"]);
 clearAudition();regionSelection=nil;clipCue={};clearRange();
 history.commit(edit,@"track",inverse,@"Removed track",replay,assets);
 [studio refresh];
}
