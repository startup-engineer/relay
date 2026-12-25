// Included by control.mm so these use the same isolated host and file fixtures.
static void checkAutomation(NSString *dir,NSString *sample){
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *source=engine.project.selected;
 success(@{@"op":@"return-add",@"name":@"Room",@"revision":revision()});
 NSString *bus=engine.project.selected;
 auto catalog=success(@{@"op":@"automation-targets",@"track":source});
 assert([catalog[@"targets"] count]==4);
 auto gain=@{@"kind":@"gain"},pan=@{@"kind":@"pan"},mute=@{@"kind":@"mute"};
 auto send=@{@"kind":@"send",@"return":bus};
 auto point=[](unsigned tick,double v,NSString *shape=@"linear"){
  return @{@"tick":@(tick),@"value":@(v),@"shape":shape};
 };
 auto replace=[](NSDictionary *target,NSArray *points){
  return @{@"action":@"replace",@"target":target,@"points":points};
 };
 auto batch=[&](NSArray *edits){
  return @{@"op":@"automation-edit",@"revision":revision(),@"track":source,@"edits":edits,@"client":@"test.lanes"};
 };
 auto lane=replace(gain,@[point(0,0),point(960,1)]);
 auto stale=batch(@[lane]);
 auto before=engine.project.document;
 rejected(batch(@[lane,replace(pan,@[point(0,2)])]),@"invalid_request");
 rejected(batch(@[replace(mute,@[point(0,1)])]),@"invalid_request");
 rejected(batch(@[replace(send,@[point(0,1),point(0,0)])]),@"invalid_request");
 rejected(batch(@[replace(@{@"kind":@"send",@"return":source},@[point(0,1)])]),@"invalid_request");
 assert([engine.project.document isEqual:before]);
 auto first=success(batch(@[lane,replace(pan,@[point(0,-1),point(960,1)]),
    replace(send,@[point(0,.4)]),replace(mute,@[point(0,0,@"hold"),point(960,1,@"hold")])]));
 assert([first[@"version"] intValue]==6&&[first[@"undoClient"] isEqual:@"test.lanes"]);
 assert([first[@"selected"] isEqual:bus]);
 rejected(stale,@"conflict");
 auto after=engine.project.document;
 auto undo=[](){success(@{@"op":@"project-undo",@"revision":revision()});};
 undo();assert([engine.project.document isEqual:before]);
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert([engine.project.document isEqual:after]);
 assert([trackState(source)[@"automationStatus"] count]==4);
 {
  RenderAccess::Claim busy(renderAccess);
  rejected(batch(@[replace(gain,@[point(0,.8)])]),@"busy");
 }
 assert([engine.project.document isEqual:after]);
 success(@{@"op":@"track-mix",@"track":source,@"revision":revision(),@"gain":@0.4});
 assert(![Automation::laneFor(trackState(source)[@"automation"],gain)[@"enabled"] boolValue]);
 assert([Automation::laneFor(trackState(source)[@"automation"],pan)[@"enabled"] boolValue]);
 undo();assert([engine.project.document isEqual:after]);
 success(@{@"op":@"send-set",@"track":source,@"revision":revision(),@"target":bus,@"gain":@0.3});
 assert(![Automation::laneFor(trackState(source)[@"automation"],send)[@"enabled"] boolValue]);
 undo();assert([engine.project.document isEqual:after]);
 NSMutableDictionary *legacy=[after mutableCopy];legacy[@"version"]=@5;
 assert(![RelayProject read:legacy]);
 rejected(@{@"op":@"track-remove",@"track":bus,@"revision":revision()});
 success(batch(@[@{@"action":@"enable",@"target":send,@"enabled":@NO}]));
 assert(![Automation::laneFor(trackState(source)[@"automation"],send)[@"enabled"] boolValue]);
 success(@{@"op":@"automation-reset",@"track":source,@"revision":revision()});
 assert([engine.project.document isEqual:after]);
 NSString *path=[dir stringByAppendingPathComponent:@"lanes.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":path}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":path,@"discard":@YES}));
 assert([engine.project.document isEqual:after]);
 NSMutableArray *deletes=[NSMutableArray array];
 for(NSDictionary *t in @[gain,pan,mute,send])[deletes addObject:@{@"action":@"delete",@"target":t}];
 success(batch(deletes));assert([engine.project.document isEqual:before]);
 undo();assert([engine.project.document isEqual:after]);
 puts("PASS: automation discovery, atomic batches, revision, stepped validation, reference safety, undo and recall");
}
