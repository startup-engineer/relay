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

static void checkRecording(NSString *dir,NSString *sample){
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *a=engine.project.selected;
 finishOperation(beginOperation(addSample(sample)));
 NSString *b=engine.project.selected;
 auto cmd=[](NSString *op){return @{@"op":op,@"revision":revision(),@"client":@"test.record"};};
 auto block=[](unsigned word=0){
  if(word)input.receive(word,0,input.sourceToken(0));
  float l[512],r[512];
  struct {UInt32 count;AudioBuffer ch[2];} out={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
  assert(!engine.mixTracks(nullptr,nullptr,512,(AudioBufferList*)&out));
 };
 rejected(cmd(@"record-start"),@"invalid_request");
 for(NSString *key in @[a,b])
  success(@{@"op":@"track-arm",@"track":key,@"revision":revision(),@"armed":@YES,@"additive":@YES});
 // Existing clips cannot be partially overwritten by a failed batch.
 auto before=engine.project.document;
 success(@{@"op":@"seek",@"tick":@960});
 auto selection=success(@{@"op":@"range-select",@"revision":revision(),@"tracks":@[a],@"startTick":@0,@"endTick":@3840});
 NSString *token=selection[@"rangeSelection"][@"selectionId"];
 success(@{@"op":@"range-loop",@"revision":revision(),@"selectionId":token,@"enabled":@YES});
 rejected(cmd(@"record-start"),@"invalid_request");
 success(@{@"op":@"range-loop",@"revision":revision(),@"selectionId":token,@"enabled":@NO});
 success(@{@"op":@"seek",@"tick":@960});
 auto stale=cmd(@"record-cancel");
 success(cmd(@"record-start"));
 rejected(stale,@"conflict");
 rejected(@{@"op":@"track-arm",@"track":b,@"revision":revision(),@"armed":@NO},@"busy");
 rejected(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES},@"busy");
 rejected(@{@"op":@"track-remove",@"track":a,@"revision":revision()});
 rejected(@{@"op":@"tempo",@"bpm":@77});
 rejected(@{@"op":@"seek",@"tick":@0});
 block();block(0x20903c55);block(0x20b0407f);block(0x20803c00);block(0x20b04000);
 assert([projectState()[@"recording"][@"noteCount"] intValue]==1);
 success(@{@"op":@"pause"});
 assert(!recording&&!engine.transport.running());
 auto after=engine.project.document;
 for(NSString *key in @[a,b]){
  NSDictionary *part=trackState(key)[@"clip"][@"placements"][0];
  assert([part[@"startTick"] intValue]==960&&[part[@"notes"] count]==1);
  NSDictionary *note=part[@"notes"][0];
  assert([note[@"key"] intValue]==60&&[note[@"velocity"] intValue]==85);
  assert([note[@"duration"] intValue]>2*[note[@"tick"] intValue]);
 }
 assert([projectState()[@"undoClient"] isEqual:@"test.record"]);
 success(cmd(@"project-undo"));assert([engine.project.document isEqual:before]);
 success(cmd(@"project-redo"));assert([engine.project.document isEqual:after]);
 success(@{@"op":@"seek",@"tick":@960});
 success(cmd(@"record-start"));block(0x20903e40);block(0x20803e00);
 checkError(request(cmd(@"record-stop")));
 assert(hasPendingTake()&&[engine.project.document isEqual:after]);
 assert([success(@{@"op":@"record-state"})[@"recording"][@"notes"] count]==1);
 rejected(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES},@"busy");
 success(@{@"op":@"record-commit",@"startTick":@7680,@"revision":revision()});
 assert(!recording&&[trackState(a)[@"clip"][@"placements"] count]==2);
 auto placed=engine.project.document;
 success(cmd(@"record-start"));block(0x20903c40);block(0x20803c00);success(cmd(@"record-cancel"));
 assert(!recording&&[engine.project.document isEqual:placed]);
 success(cmd(@"record-start"));block();success(@{@"op":@"stop"});
 assert(!recording&&[engine.project.document isEqual:placed]);
 // An intervening MIDI edit is never overwritten, even in an empty range.
 success(@{@"op":@"seek",@"tick":@15360});
 success(cmd(@"record-start"));block(0x20903060);block(0x20803000);
 success(@{@"op":@"midi-edit",@"action":@"add",@"track":b,@"startTick":@23040,@"revision":revision()});
 auto concurrent=engine.project.document;
 auto pending=request(cmd(@"record-stop"));
 assert([pending[@"code"] isEqual:@"conflict"]&&[pending[@"revision"] isEqual:revision()]);
 assert(hasPendingTake()&&[engine.project.document isEqual:concurrent]);
 success(cmd(@"record-cancel"));success(cmd(@"project-undo"));
 assert([engine.project.document isEqual:placed]);
 NSString *path=[dir stringByAppendingPathComponent:@"recorded.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"path":path,@"revision":revision()}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"path":path,@"revision":revision(),@"discard":@YES}));
 assert([engine.project.document isEqual:placed]&&!trackArmed(0)&&!trackArmed(1));
 puts("PASS: armed multitrack capture, timing, sustain, atomic history, conflict recovery, cancellation and recall");
}

static void checkTakeSegments(){
 MidiTake tape;
 assert(tape.begin(48000,120,0));
 BeatClock clock{48000,120};
 tape.push(clock.frame(16*BeatClock::bar-240),0,0x903c40);
 tape.push(clock.frame(16*BeatClock::bar+240),0,0x803c00);
 assert(tape.finish(clock.frame(17*BeatClock::bar)));
 auto parts=TakePlacement::segments(tape,240,17*BeatClock::bar);
 assert(parts.count==2&&[parts[0][@"bars"] intValue]==16&&[parts[1][@"bars"] intValue]==1);
 assert([parts[1][@"startTick"] intValue]==16*BeatClock::bar+240);
 for(NSDictionary *part in parts)assert([part[@"notes"][0][@"duration"] intValue]==240);
 assert(tape.begin(48000,120,0));
 for(unsigned tick=0;tick<2*BeatClock::bar;tick+=24){
  tape.push(clock.frame(tick),0,0x903c40);
  tape.push(clock.frame(tick+12),0,0x803c00);
 }
 assert(tape.finish(clock.frame(2*BeatClock::bar)));
 parts=TakePlacement::segments(tape,0,2*BeatClock::bar);
 assert(parts.count==2&&[parts[0][@"notes"] count]==160&&[parts[1][@"notes"] count]==160);
 puts("PASS: MIDI recording clips split on bar and density bounds");
}
