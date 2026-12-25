// Only the sparse map for this track belongs to the history entry. Compile
// new connections before publication. Level-only changes reuse the live plan.
static void applySends(unsigned index,NSDictionary *values,HistoryEdit edit,NSNumber *destination=nil,float gain=0){
 auto before=inverseFields(index,values);
 auto draft=[engine.project draft];
 require([draft update:index values:values],@"Invalid send routing");
 if(!destination)require(Automation::validRouting(draft.tracks),@"Check return targets and send automation for a cycle");
 if(destination&&gain>0){
  unsigned to=destination.unsignedIntValue;
  bool updated=false;
  publishArrangement([&]() noexcept {
   auto plan=engine.routes.get();
   updated=plan&&relay_routes_set_gain(plan,index,to,gain);
  });
  require(updated,@"Send is no longer connected");
 }else{
  auto next=prepareRoutes(draft,engine.voices);
  publishArrangement([&]() noexcept {engine.routes.swap(next);});
 }
 engine.project=draft;
 refreshAutomation(index);
 if(index<scroll.rows.count)[scroll.rows[index] syncSends];
 history.commit(edit,@"send",before,@"Updated send",[](HistoryEdit e){
  applySends(trackIndex(e.entry),e.entry[@"values"],e);
 },nil,laneBytes(before[@"values"][@"automation"]));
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

 NSMutableDictionary *sends=[current mutableCopy]?:[NSMutableDictionary dictionary];
 if(gain.doubleValue>0)sends[target]=gain;
 else [sends removeObjectForKey:target];
 auto values=overrideLanes(index,@{@"sends":sends.count?(id)sends:NSNull.null},target);
 if(!values[@"automation"]&&[current[target] doubleValue]==gain.doubleValue)return;
 applySends(index,values,edit,current[target]&&!values[@"automation"]?@(destination):nil,gain.floatValue);
}
