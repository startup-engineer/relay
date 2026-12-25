// A latency notification only flags the affected AU. While its plan is
// stale, use aligned dry for effects and silence for sources. Publish the chain and
// graph together, without creating a project edit or resetting playback.
static void refreshLatencyPlans(){
 for(unsigned i=0;i<engine.voices.size();++i){
  auto &v=*engine.voices[i];
  bool sourceChanged=v.instrument.latencyChanged();
  if(!sourceChanged&&std::none_of(v.rack.devices.begin(),v.rack.devices.end(),[](auto &fx){return fx->latencyChanged();}))continue;
  @try{
   EffectChain next;
   v.rack.prepare(engine.project.tracks[i][@"inserts"],next,true);
   unsigned source=sourceChanged?v.instrument.refreshLatency():v.instrument.latency();
   auto nodes=routeNodes(engine.voices);
   nodes[i]=routeNode(v,next.latency(),source);
   auto routes=prepareRoutes(engine.project,nodes);
   publishArrangement([&]() noexcept {
    v.chain.swap(next);
    engine.routes.swap(routes);
    if(sourceChanged)v.instrument.acknowledgeLatency();
    for(auto &fx:v.rack.devices)fx->acknowledgeLatency();
   });
  }@catch(NSException *e){
   showIssue(e.reason);
  }
 }
}

static void loadInsert(NSDictionary *,HistoryEdit,MediaCompletion);
static void commitInsert(NSDictionary *q,HistoryEdit edit,EffectHandle added={}){
 unsigned i=trackIndex(q);
 auto &voice=*engine.voices[i];
 NSString *key=q[@"device"],*action=q[@"action"];
 NSArray *order=engine.project.tracks[i][@"inserts"]?:@[];
 if([action isEqual:@"remove"])
  for(NSDictionary *lane in engine.project.tracks[i][@"automation"])
   require(![lane[@"target"][@"device"] isEqual:key],@"Delete this effect’s automation before removing it");
 auto plan=planInsert(order,action,key,q);
 if([plan.order isEqual:order])return;
 auto project=[engine.project draft];
 require([project update:i values:@{@"inserts":plan.order.count?plan.order:NSNull.null}],@"Invalid insert edit");
 NSMutableDictionary *inverse=[plan.inverse mutableCopy];
 inverse[@"device"]=key;inverse[@"track"]=q[@"track"];
 NSData *archive=nil;
 HistoryReplay replay=[](HistoryEdit e){commitInsert(e.entry,e);};
 if([action isEqual:@"remove"]){
  auto snapshot=voice.rack.snapshot(voice.rack.index(key),order);
  archive=[NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  require(archive.length,@"Unable to preserve effect state");
  inverse[@"archive"]=archive;
  replay=[](HistoryEdit e,MediaCompletion done){loadInsert(e.entry,e,done);};
 }
 EffectRack next;
 for(NSDictionary *row in plan.order){
  NSString *identifier=row[@"id"];
  next.devices.push_back(added&&[identifier isEqual:key]?added:voice.rack.devices[voice.rack.index(identifier)]);
 }
 EffectChain chain;
 next.prepare(plan.order,chain);
 auto routes=prepareRoutes(project,engine.voices,i,chain.latency());
 publishArrangement([&]() noexcept {
  engine.routes.swap(routes);
  voice.chain.swap(chain);
  voice.rack.devices.swap(next.devices);
 });
 engine.project=project;
 refreshAutomation(i);
 history.commit(edit,@"insert",inverse,@"Updated device chain",replay,nil,archive.length);
 refreshDevices();
}

static void loadInsert(NSDictionary *request,HistoryEdit edit,MediaCompletion done){
 auto revision=documentRevision;
 double sampleRate=rate;
 loadMedia<EffectHandle>(@"Loading effect…",^(EffectHandle &fx){
  NSDictionary *descriptor=request[@"descriptor"];
  if(request[@"archive"])descriptor=[NSPropertyListSerialization propertyListWithData:request[@"archive"] options:0 format:nil error:nil];
  require([descriptor isKindOfClass:NSDictionary.class],@"Missing effect state");
  fx=std::make_shared<Effect>(descriptor,sampleRate);
 },^(EffectHandle &fx){
  checkRevision(revision);
  NSMutableDictionary *q=[request mutableCopy];q[@"descriptor"]=fx->descriptor;
  commitInsert(q,edit,fx);
 },done);
}

static NSDictionary *deviceCommand(NSDictionary *q,NSString *client){
 NSString *action=textField(q,@"action");
 unsigned index=trackIndex(q);
 auto &voice=*engine.voices[index];
 if([action isEqual:@"add"]){
  checkFields(q,@[@"action",@"type",@"subtype",@"manufacturer",@"name",@"index"]);
  for(NSString *k in @[@"type",@"subtype",@"manufacturer"])require(integerIn(q[k],1,UINT32_MAX),@"Expected numeric component codes");
  require(!q[@"index"]||integerIn(q[@"index"],0,unsigned(voice.rack.devices.size())),@"Invalid index");
  require(voice.rack.devices.size()<32,@"Maximum 32 inserts");
  expect(canStartImport(),@"busy",@"Wait for media loading");
  NSString *key=NSUUID.UUID.UUIDString;
  auto descriptor=@{@"id":key,@"name":textField(q,@"name"),@"type":q[@"type"],@"subtype":q[@"subtype"],
                    @"manufacturer":q[@"manufacturer"],@"bypass":@NO};
  NSMutableDictionary *request=[q mutableCopy];
  request[@"device"]=key;request[@"descriptor"]=descriptor;
  return scheduleOperation(@"device-edit",client,^(MediaCompletion done){
   loadInsert(request,{client},^(NSException *error){
    if(error)showIssue(error.reason);
    done(error);
   });
  });
 }
 NSString *key=textField(q,@"device");
 auto &effect=voice.rack.at(key);
 if([action isEqual:@"set"]){
  checkFields(q,@[@"action",@"device",@"id",@"value"]);
  require(integerIn(q[@"id"],0,UINT32_MAX)&&[q[@"value"] isKindOfClass:NSNumber.class]&&!clipFlag(q[@"value"]),@"Expected parameter ID and value");
  return commitParameter(index,[q[@"id"] unsignedIntValue],[q[@"value"] floatValue],{client},key);
 }
 if([action isEqual:@"editor"]){
  checkFields(q,@[@"action",@"device"]);
  [effect.openEditor() makeKeyAndOrderFront:nil];
 }else{
  NSArray *fields=@[@"action",@"device"];
  if([action isEqual:@"move"])fields=[fields arrayByAddingObject:@"index"];
  if([action isEqual:@"bypass"])fields=[fields arrayByAddingObject:@"bypass"];
  checkFields(q,fields);
  commitInsert(q,{client});
 }
 return readTrack(index,false);
}

static void deviceAction(NSString *action,NSString *track,NSString *device,NSDictionary *options){
 NSMutableDictionary *q=[options mutableCopy]?:[NSMutableDictionary dictionary];
 q[@"op"]=@"device-edit";q[@"action"]=action;q[@"track"]=track;q[@"device"]=device;q[@"revision"]=projectRevision();
 dispatchDesktop(q,nil);
}
