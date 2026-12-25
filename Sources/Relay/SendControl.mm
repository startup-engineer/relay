// Only the sparse map for this track belongs to the history entry. Compile
// the whole topology first so a cycle or busy graph cannot leave a half edit.
static void applySends(unsigned index,NSDictionary *values,HistoryEdit edit){
 auto before=inverseFields(index,values);
 auto draft=[engine.project draft];
 require([draft update:index values:values],@"Invalid send routing");
 auto next=prepareRoutes(draft,engine.voices);
 publishArrangement([&]() noexcept {engine.routes.swap(next);});
 engine.project=draft;
 history.commit(edit,@"send",before,@"Updated send",[](HistoryEdit e){
  applySends(trackIndex(e.entry),e.entry[@"values"],e);
 });
}

static void editSend(NSDictionary *q,HistoryEdit edit){
 checkFields(q,@[@"target",@"gain"]);
 unsigned index=trackIndex(q);
 NSString *target=textField(q,@"target");
 unsigned destination=trackIndex(@{@"track":target});
 require(index!=destination&&[engine.project.tracks[destination][@"kind"] isEqual:@"return"],
         @"Choose a different return track");
 NSNumber *gain=q[@"gain"];
 require(trackNumberIn(gain,0,1),@"Send gain must be a number from 0 to 1");
 NSDictionary *current=engine.project.tracks[index][@"sends"];
 if([current[target] doubleValue]==gain.doubleValue)return;
 NSMutableDictionary *sends=[current mutableCopy]?:[NSMutableDictionary dictionary];
 if(gain.doubleValue>0)sends[target]=gain;
 else [sends removeObjectForKey:target];
 applySends(index,@{@"sends":sends.count?(id)sends:NSNull.null},edit);
}
