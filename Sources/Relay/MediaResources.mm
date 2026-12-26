#include <unordered_set>

static NSDictionary *mediaBucket(const MediaFootprint &usage){
 return @{@"assets":@(usage.assets),@"memoryBudgetBytes":@(usage.memoryBytes()),
          @"pcmBytes":@(usage.pcmBytes),@"waveformBytes":@(usage.waveformBytes),
          @"cacheBytes":@(usage.cacheBytes),@"temporaryBytes":@(usage.temporaryBytes),
          @"streamDescriptors":@(usage.descriptors)};
}

// Main control thread only. Visit in ownership order, so aliases in history
// never inflate the live total. Paths can refer to different allocations.
static NSDictionary *mediaResources(){
 std::unordered_set<const void *> counted;
 MediaFootprint live,pending,retained,clipboard,total;
 auto charge=[&](MediaFootprint &bucket,RegionAsset *asset){
  if(!asset||!asset->sample.frames()||!counted.insert((__bridge const void *)asset).second)return;
  bucket.add(asset.footprint);
 };
 for(unsigned i=0;i<engine.voices.size();++i){
  auto &voice=*engine.voices[i];
  charge(live,voice.primary);
  for(NSString *path in voice.regions.sources)charge(live,voice.regions.sources[path]);
 }
 bool hasPending=hasPendingTake();
 if(hasPending)for(NSString *path in recording->assets)charge(pending,recording->assets[path]);
 for(RegionAsset *asset in history.retained)charge(retained,asset);
 for(const auto &item:ArrangementEdit::clipboard.items)charge(clipboard,item.asset);
 total.add(live);total.add(pending);total.add(retained);total.add(clipboard);
 auto archives=[](ArrangementHistory::Stack *stack){
  uint64_t bytes=0;
  for(HistoryAction *action in stack)bytes+=action.archiveBytes;
  return bytes;
 };
 return @{@"revision":projectRevision(),@"hasPendingTake":@(hasPending),
          @"total":mediaBucket(total),@"live":mediaBucket(live),
          @"pendingOnly":mediaBucket(pending),@"historyOnly":mediaBucket(retained),@"clipboardOnly":mediaBucket(clipboard),
          @"undoArchiveBytes":@(archives(history.undo)),@"redoArchiveBytes":@(archives(history.redo))};
}
