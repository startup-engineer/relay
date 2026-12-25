// AU state lives in the plug-in until save. Store only one exposed value and
// its explicit override bit, never a plug-in instance or a preset per write.
static NSDictionary *commitParameter(unsigned i,UInt32 id,float value,HistoryEdit edit,NSString *device=nil){
 auto &voice=*engine.voices[i];
 auto &au=device?voice.rack.at(device).au:voice.instrument;
 require(au.unit,@"Select an instrument track first");
 NSDictionary *target=device?@{@"kind":@"insert",@"device":device,@"parameter":@(id)}
                            :@{@"kind":@"instrument",@"parameter":@(id)};
 require(![Automation::laneFor(engine.project.tracks[i][@"automation"],target)[@"enabled"] boolValue],
         @"Disable this parameter’s automation before setting it");
 auto param=au.writableParam(id);
 NSNumber *number=param[@"id"];
 NSString *key=number.stringValue;
 bool wasExplicit=au.edits[key]!=nil;
 float before=au.get(id);
 require(std::isfinite(before),@"Cannot undo an unreadable parameter");
 bool explicitValue=true;
 if(edit.entry){
  expect([au.plugin isEqual:edit.entry[@"plugin"]]&&before==[edit.entry[@"expected"] floatValue]&&
         wasExplicit==[edit.entry[@"expectedOverride"] boolValue],@"conflict",
         @"The instrument parameter changed outside Relay. Restore its previous value before replaying.");
  explicitValue=[edit.entry[@"override"] boolValue];
 }
 if(before==value&&wasExplicit==explicitValue)return au.readParam(id);
 // Validate both directions before changing the AU. An out-of-range sentinel
 // can be readable without being a legal value for an inverse write.
 Instrument::validateParam(param,before);
 au.setParam(param,value);
 NSDictionary *result=nil;
 float after=0;
 @try{
  result=au.readParam(id);
  after=[result[@"value"] floatValue];
  Instrument::validateParam(param,after);
  // Forward edits may be quantized, but history must restore exact readback.
  expect(!edit.entry||after==value,@"conflict",@"Instrument rejected the saved parameter value");
 }@catch(NSException *error){
  @try{
   au.setParam(param,before);
   require(au.get(id)==before,@"Could not verify parameter rollback");
  }@catch(NSException *rollback){
   changed(@"Instrument rollback failed");
   expect(false,@"rollback_failed",@"Check the instrument. Its parameter could not be restored.");
  }
  @throw error;
 }
 if(explicitValue)au.edits[key]=@YES;
 else [au.edits removeObjectForKey:key];
 if(after!=before||wasExplicit!=explicitValue){
  auto inverse=@{@"track":engine.project.tracks[i][@"id"],@"device":device?:@"",@"plugin":au.plugin,@"id":number,
                 @"value":@(before),@"override":@(wasExplicit),@"expected":@(after),@"expectedOverride":@(explicitValue)};
  NSString *message=[NSString stringWithFormat:@"%@   /   Parameter %@ → %@",au.plugin,number,result[@"value"]];
  history.commit(edit,@"parameter",inverse,message,[](HistoryEdit e){
   commitParameter(trackIndex(e.entry),[e.entry[@"id"] unsignedIntValue],[e.entry[@"value"] floatValue],e,
                   [e.entry[@"device"] length]?e.entry[@"device"]:nil);
  });
 }
 return result;
}
