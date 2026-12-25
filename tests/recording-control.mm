// Isolated host. No CoreMIDI endpoint or second desktop session required.
static void checkArm(NSString *sample){
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *a=engine.project.selected;
 finishOperation(beginOperation(addSample(sample)));
 NSString *b=engine.project.selected;
 success(@{@"op":@"return-add",@"name":@"Room",@"revision":revision()});
 auto arm=[](NSString *key,bool value,bool additive=false){
  return @{@"op":@"track-arm",@"track":key,@"revision":revision(),@"armed":@(value),@"additive":@(additive)};
 };
 rejected(arm(engine.project.selected,true),@"invalid_request");
 auto stale=arm(b,true);
 auto first=success(arm(a,true));
 assert([first[@"selected"] isEqual:a]&&[trackState(a)[@"armed"] boolValue]);
 rejected(stale,@"conflict");
 success(arm(b,true));
 assert(!trackArmed(0)&&trackArmed(1));
 success(arm(a,true,true));
 assert(trackArmed(0)&&trackArmed(1));
 success(@{@"op":@"track-move",@"track":a,@"revision":revision(),@"index":@1});
 assert(trackArmed(0)&&trackArmed(1));
 success(arm(a,false));
 assert(trackArmed(0)&&!trackArmed(1));
 success(@{@"op":@"track-remove",@"track":b,@"revision":revision()});
 assert(!trackArmed(0)&&!trackArmed(1));
 puts("PASS: exclusive and additive arm, ownership across move and removal, return and revision guards");
}
