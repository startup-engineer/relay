// One target vocabulary for the editor, IPC and saved lanes. Enumerate the
// plug-in catalog only on request, never on a UI timer or the audio thread.
static NSDictionary *automationAUInfo(Instrument &unit,NSDictionary *target,NSDictionary *p){
 if(![p[@"automatable"] boolValue])return nil;
 float value;
 @try{value=unit.get([p[@"id"] unsignedIntValue]);}
 @catch(NSException *){return nil;}
 if(!std::isfinite(value))return nil;
 NSString *name=[NSString stringWithFormat:@"%@ · %@",unit.plugin,p[@"name"]];
 return @{@"target":target,@"name":name,@"min":p[@"min"],@"max":p[@"max"],@"value":@(value),
          @"stepped":p[@"discrete"],@"ramp":p[@"ramp"],@"unit":p[@"unit"]};
}
static NSDictionary *automationInfo(unsigned i,NSDictionary *target){
 if(!Automation::validTarget(target)||i>=engine.voices.size())return nil;
 NSDictionary *track=engine.project.tracks[i];
 NSString *kind=target[@"kind"];
 if(target[@"parameter"]){
  auto *unit=Automation::unitFor(*engine.voices[i],target);
  return unit?automationAUInfo(*unit,target,Automation::parameterInfo(*unit,target)):nil;
 }
 if([kind isEqual:@"send"]){
  NSString *key=target[@"return"];
  for(NSDictionary *bus in engine.project.tracks){
   if(![key isEqual:bus[@"id"]]||![bus[@"kind"] isEqual:@"return"]||[key isEqual:track[@"id"]])continue;
   return @{@"target":target,@"name":[@"Send · " stringByAppendingString:bus[@"name"]],
            @"min":@0,@"max":@1,@"value":track[@"sends"][key]?:@0,@"stepped":@NO};
  }
  return nil;
 }
 return @{@"target":target,@"name":kind.capitalizedString,@"value":@([track[kind] doubleValue]),
          @"min":[kind isEqual:@"pan"]?@-1:@0,@"max":@1,@"stepped":@([kind isEqual:@"mute"])};
}
static NSDictionary *automationTargets(NSDictionary *q){
 checkFields(q,@[@"target"]);
 unsigned i=trackIndex(q);
 NSMutableArray *out=[NSMutableArray array];
 if(q[@"target"]){
  NSDictionary *info=automationInfo(i,q[@"target"]);
  expect(info!=nil,@"not_found",@"Unavailable automation target");
  [out addObject:info];
 }else{
  for(NSString *kind in @[@"gain",@"pan",@"mute"])[out addObject:automationInfo(i,@{@"kind":kind})];
  for(NSDictionary *bus in engine.project.tracks){
   if(![bus[@"kind"] isEqual:@"return"])continue;
   NSDictionary *info=automationInfo(i,@{@"kind":@"send",@"return":bus[@"id"]});
   if(info)[out addObject:info];
  }
  auto append=[&](Instrument &unit,NSString *device){
   for(NSDictionary *p in unit.params){
    if(![p[@"automatable"] boolValue])continue;
    auto t=device?@{@"kind":@"insert",@"device":device,@"parameter":p[@"id"]}:
                  @{@"kind":@"instrument",@"parameter":p[@"id"]};
    NSDictionary *info=automationAUInfo(unit,t,p);
    if(info)[out addObject:info];
   }
  };
  auto &voice=*engine.voices[i];
  append(voice.instrument,nil);
  for(auto &fx:voice.rack.devices)append(fx->au,fx->descriptor[@"id"]);
 }
 return @{@"targets":out,@"revision":projectRevision(),@"track":q[@"track"]};
}

static void applyAutomation(unsigned i,NSArray *lanes,HistoryEdit edit){
 NSArray *old=engine.project.tracks[i][@"automation"]?:@[];
 if([old isEqual:lanes])return;
 auto draft=[engine.project draft];
 require([draft update:i values:@{@"automation":lanes.count?lanes:NSNull.null}],@"Invalid automation lanes, targets or point order");
 require(Automation::validRouting(draft.tracks),@"Check send destination and routing cycles");
 Automation::validateBindings(lanes,*engine.voices[i]);
 NSDictionary *before=@{@"track":engine.project.tracks[i][@"id"],@"lanes":old};
 size_t bytes=laneBytes(old);
 auto routes=prepareRoutes(draft,engine.voices);
 auto &voice=*engine.voices[i];
 AUAutomation next;
 next.prepare(lanes,voice.instrument,voice.rack,voice.auAutomation);
 publishArrangement([&]() noexcept {
  engine.routes.swap(routes);
  voice.auAutomation.swap(next);
 });
 engine.project=draft;
 if(voice.auAutomation.restoreRemoved())showIssue(@"Plug-in could not restore a parameter after automation");
 refreshAutomation(i);
 history.commit(edit,@"automation",before,@"Edited automation",[](HistoryEdit e){
  applyAutomation(trackIndex(e.entry),e.entry[@"lanes"],e);
 },nil,bytes);
}
static void editAutomation(NSDictionary *q,HistoryEdit edit){
 unsigned i=trackIndex(q);
 NSMutableArray *lanes=[engine.project.tracks[i][@"automation"] mutableCopy]?:[NSMutableArray array];
 if([q[@"op"] isEqual:@"automation-reset"]){
  checkFields(q,@[]);
  for(NSUInteger j=0;j<lanes.count;j++){
   NSMutableDictionary *lane=[lanes[j] mutableCopy];lane[@"enabled"]=@YES;lanes[j]=lane;
  }
 }else{
  NSArray *batch=q[@"edits"];
  if(batch){
   checkFields(q,@[@"edits"]);
   require([batch isKindOfClass:NSArray.class]&&batch.count&&batch.count<=Automation::maxLanes,@"Expected a nonempty automation batch");
  }else batch=@[q];
  for(NSDictionary *change in batch){
   require([change isKindOfClass:NSDictionary.class],@"Expected an automation action");
   if(change!=q)require(!change[@"track"]&&!change[@"revision"]&&!change[@"op"]&&!change[@"key"],@"Batch edits share one track and revision");
   NSString *action=textField(change,@"action");
   NSDictionary *target=change[@"target"];
   require(Automation::validTarget(target),@"Invalid automation target");
   NSDictionary *old=Automation::laneFor(lanes,target);
   if([action isEqual:@"delete"]){
    checkFields(change,@[@"action",@"target"]);
    expect(old!=nil,@"not_found",@"Unknown automation lane");
    [lanes removeObjectIdenticalTo:old];continue;
   }
   NSArray *points=nil;
   if([action isEqual:@"replace"]){
    checkFields(change,@[@"action",@"target",@"points",@"enabled"]);
    points=change[@"points"];
    require([points isKindOfClass:NSArray.class]&&points.count,@"Supply points in ascending tick order");
   }else{
    require([action isEqual:@"enable"]&&change[@"enabled"],@"Use replace, enable or delete");
    checkFields(change,@[@"action",@"target",@"enabled"]);
    expect(old!=nil,@"not_found",@"Unknown automation lane");
    points=old[@"points"];
   }
   NSNumber *enabled=change[@"enabled"]?:old[@"enabled"]?:@YES;
   require(clipFlag(enabled),@"Expected boolean enabled");
   NSDictionary *info=automationInfo(i,target);
   require(info!=nil,@"Unavailable automation target");
   require(Automation::validPoints(points,[info[@"min"] doubleValue],[info[@"max"] doubleValue],[info[@"stepped"] boolValue]),
           @"Check point order, range and shape. Stepped parameters require integer values and hold.");
   NSDictionary *lane=@{@"target":target,@"points":points,@"enabled":enabled};
   if(old)lanes[[lanes indexOfObjectIdenticalTo:old]]=lane;
   else [lanes addObject:lane];
  }
 }
 applyAutomation(i,lanes,edit);
}
