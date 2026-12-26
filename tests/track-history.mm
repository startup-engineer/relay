// Runs with the mixed range fixture after its secondary file was removed.
static void checkTrackHistory(NSString *dir){
 auto undo=[](){return success(@{@"op":@"project-undo",@"revision":revision()});};
 auto redo=[](){return success(@{@"op":@"project-redo",@"revision":revision()});};
 auto prior=engine.project.document;
 auto stable=engine.voices[0];
 auto port=engine.voices[1]->port.id;
 auto primary=engine.voices[1]->primary;
 auto shared=engine.voices[1]->regions.spans[0].asset;
 // Three separate primaries for the same path, plus a shared region source.
 auto initial=resources();
 assert([initial[@"live"][@"assets"] isEqual:@4]&&[initial[@"historyOnly"][@"assets"] isEqual:@0]);
 auto before=history.undo.count;
 auto removed=success(@{@"op":@"track-remove",@"revision":revision(),@"track":@"y",@"client":@"arranger"});
 assert(history.undo.count==before+1&&[removed[@"undoClient"] isEqual:@"arranger"]);
 assert(history.mediaBytes==primary.storageBytes+engine.voices[0]->regions.sources.allValues.firstObject.storageBytes);
 auto remaining=resources();
 assert([remaining[@"live"][@"assets"] isEqual:@3]&&[remaining[@"total"] isEqual:initial[@"total"]]);
 assert([remaining[@"historyOnly"][@"memoryBudgetBytes"] unsignedLongLongValue]==primary.storageBytes);
 auto compact=engine.project.document;
 auto rev=revision();
 {
  RenderAccess::Claim claim(renderAccess);assert(claim);
  rejected(@{@"op":@"project-undo",@"revision":rev});
  assert([engine.project.document isEqual:compact]&&history.undo.count==before+1&&!history.redo.count);
 }
 [studio undoArrangement:nil];
 assert([engine.project.document isEqual:prior]&&engine.voices[0]==stable);
 assert(engine.voices[1]->port.id!=port&&engine.voices[1]->primary==primary);
 assert(engine.voices[1]->regions.spans[0].asset==shared&&!history.mediaBytes);
 assert([history.redo.lastObject.client isEqual:@"arranger"]);
 undo(); // The older two-lane MIDI/audio edit still addresses the restored track.
 assert(engine.voices[1]->regions.spans.size()==1);
 redo();redo();
 assert([engine.project.document isEqual:compact]);
 undo();
 auto source=[dir stringByAppendingPathComponent:@"owned.wav"];
 writeSilence(source);
 NSMutableDictionary *add=[addSample(source) mutableCopy];add[@"client"]=@"producer";
 finishOperation(beginOperation(add));
 assert(!history.redo.count&&[history.undo.lastObject.client isEqual:@"producer"]);
 auto full=engine.project.document;
 auto pcm=engine.current()->sample.pcm.data();
 assert([NSFileManager.defaultManager removeItemAtPath:source error:nil]);
 undo();
 assert([engine.project.document isEqual:prior]&&history.mediaBytes);
 [studio redoArrangement:nil];
 assert([engine.project.document isEqual:full]&&engine.current()->sample.pcm.data()==pcm);
 assert(!history.mediaBytes);
 puts("PASS: track restore, identity, selection, shared media, busy rollback, branch and older mixed replay");
}

// Exercise an AU snapshot without a real plug-in or device. The component
// name is intentionally absent so the worker must leave the cursor intact.
static void checkMissingInstrument(){
 AudioComponentPlugInInterface api{};
 auto row=[RelayProject newTrack:NSUUID.UUID.UUIDString kind:@"instrument"];
 auto track=std::make_unique<Track>(engine.nextID++);
 track->instrument.plugin=row[@"source"];
 track->instrument.direct=&api;
 api.Lookup=[](SInt16)->AudioComponentMethod{return nullptr;};
 insertProjectTrack(row,std::move(track),{});
 auto remove=@{@"op":@"track-remove",@"track":row[@"id"],@"revision":revision()};
 auto previous=history.undo.lastObject;
 rejected(remove);
 assert(history.undo.lastObject==previous&&[engine.project.selected isEqual:row[@"id"]]);
 api.Lookup=[](SInt16 selector)->AudioComponentMethod{
  if(selector!=kAudioUnitGetPropertySelect)return nullptr;
  auto snapshot=+[](void*,AudioUnitPropertyID,AudioUnitScope,AudioUnitElement,void *out,UInt32*)->OSStatus{
   *static_cast<CFPropertyListRef*>(out)=CFBridgingRetain(@{@"marker":@42});
   return noErr;
  };
  return reinterpret_cast<AudioComponentMethod>(snapshot);
 };
 success(remove);
 auto saved=engine.project.document;
 auto action=history.undo.lastObject;
 NSData *archive=action.patch[@"archive"];
 NSDictionary *savedRow=[NSPropertyListSerialization propertyListWithData:archive options:0 format:nil error:nil];
 assert([resources()[@"undoArchiveBytes"] unsignedLongLongValue]==archive.length);
 assert([resources()[@"redoArchiveBytes"] isEqual:@0]);
 assert(history.mediaBytes==archive.length&&[savedRow[@"state"][@"marker"] isEqual:@42]);
 auto rev=revision();
 auto pending=beginOperation(@{@"op":@"project-undo",@"revision":rev,@"client":@"test"});
 rejected(@{@"op":@"project-undo",@"revision":rev},@"busy");
 auto failed=finishOperation(pending,false);
 assert([failed[@"client"] isEqual:@"test"]&&[failed[@"revision"] isEqual:rev]);
 assert(history.undo.lastObject==action&&!history.redo.count&&[saved isEqual:engine.project.document]);
 puts("PASS: failed AU snapshot and asynchronous missing-device replay preserve project and history");
}
