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
 // An interior start is a partial first pass. Both armed tracks receive
 // one copy of each physical note, never the preview of a previous pass.
 rejected(@{@"op":@"record-mode",@"mode":@"bogus",@"revision":revision()},@"invalid_request");
 rejected(@{@"op":@"record-start",@"loopId":@"stale",@"revision":revision()},@"conflict");
 success(@{@"op":@"record-mode",@"mode":@"overdub",@"revision":revision()});
 success(@{@"op":@"seek",@"tick":@3600});
 success(@{@"op":@"record-start",@"loopId":loopBrace[@"id"],@"revision":revision()});
 rejected(@{@"op":@"record-mode",@"mode":@"replace",@"revision":revision()},@"busy");
 rejected(@{@"op":@"loop-set",@"revision":revision(),@"loopId":loopBrace[@"id"],@"enabled":@NO},@"busy");
 rejected(@{@"op":@"range-loop",@"revision":revision(),@"selectionId":token,@"enabled":@NO},@"busy");
 block(0x20903452);block(0x20803400);
 for(unsigned n=0;n<100&&engine.transport.position()>BeatClock{rate,double(engine.transport.bpm())}.frame(3000);++n)block();
 block(0x20903c60);block(0x20803c00);
 assert([success(@{@"op":@"record-state"})[@"recording"][@"pass"] intValue]==2);
 success(cmd(@"record-stop"));
 NSDictionary *last=success(@{@"op":@"record-take"})[@"take"];
 assert([last[@"passes"] intValue]==2&&[last[@"startTick"] intValue]==3600&&[last[@"notes"] count]==2);
 for(NSString *key in @[a,b]){
  NSArray *notes=trackState(key)[@"clip"][@"placements"][0][@"notes"];
  assert(notes.count==2&&[notes[0][@"key"] intValue]==60&&[notes[1][@"key"] intValue]==52);
 }
 auto layered=engine.project.document;
 success(cmd(@"project-undo"));assert([engine.project.document isEqual:before]);
 success(cmd(@"project-redo"));assert([engine.project.document isEqual:layered]);
 success(@{@"op":@"record-mode",@"mode":@"replace",@"revision":revision()});
 success(@{@"op":@"seek",@"tick":@3840});
 success(cmd(@"record-start"));
 block(0x20903655);block(0x20803600);block();block();
 success(cmd(@"record-stop"));
 for(NSString *key in @[a,b]){
  NSArray *notes=trackState(key)[@"clip"][@"placements"][0][@"notes"];
  assert(notes.count==2&&[notes[0][@"key"] intValue]==54&&[notes[1][@"key"] intValue]==52);
 }
 success(cmd(@"project-undo"));success(cmd(@"project-undo"));
 assert([engine.project.document isEqual:before]);
 success(@{@"op":@"record-mode",@"mode":@"protect",@"revision":revision()});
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
 success(@{@"op":@"record-mode",@"mode":@"replace",@"revision":revision()});
 NSString *path=[dir stringByAppendingPathComponent:@"recorded.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"path":path,@"revision":revision()}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"path":path,@"revision":revision(),@"discard":@YES}));
 assert([engine.project.document isEqual:placed]&&!trackArmed(0)&&!trackArmed(1));
 puts("PASS: armed multitrack capture, timing, sustain, atomic history, conflict recovery, cancellation and recall");
}

#include "../Sources/Relay/TakeMerge.h"
static void checkTakeMerge(){
 BeatClock clock{48000,120};
 MidiTake tape;
 auto begin=[&]{assert(tape.begin(48000,120,0));};
 auto note=[&](unsigned on,unsigned length,unsigned key,unsigned velocity){
  tape.push(clock.frame(on),0,0x900000|(key<<8)|velocity);
  tape.push(clock.frame(on+length),0,0x800000|(key<<8));
 };
 auto event=[](int on,int length,int key,int velocity){
  return @{@"tick":@(on),@"duration":@(length),@"key":@(key),@"velocity":@(velocity)};
 };
 auto check=[](NSDictionary *lane){Clip clip;assert(decodeClip(lane,clip));};
 NSDictionary *old=@{@"enabled":@YES,@"loop":@NO,@"bars":@8,
                      @"notes":@[event(100,200,50,94),event(1100,480,52,85),event(1800,300,55,65)]};
 NSDictionary *row=@{@"name":@"Keys",@"clip":old};
 // Begin inside a subrange. A partial second pass replaces the first-pass
 // attack at 1300, retains the tail at 1700 and leaves 2000+ untouched.
 begin();
 note(100,40,52,85);note(500,50,54,77);
 note(1150,40,52,72);
 assert(tape.finish(clock.frame(1250)));
 auto overdub=TakeMerge::lane(row,tape,1200,1250,1000,2000,true);
 check(overdub);
 NSDictionary *arranged=@{@"name":@"Keys",@"clip":midiLaneForTrack(row)};
 assert([overdub isEqual:TakeMerge::lane(arranged,tape,1200,1250,1000,2000,true)]);
 NSArray *expected=@[event(100,200,50,94),event(1100,200,52,85),event(1300,40,52,85),
                     event(1350,40,52,72),event(1700,50,54,77),event(1800,300,55,65)];
 assert([overdub[@"placements"][0][@"notes"] isEqual:expected]&&![overdub[@"loop"] boolValue]);
 auto replace=TakeMerge::lane(row,tape,1200,1250,1000,2000,false);
 check(replace);
 expected=@[event(100,200,50,94),event(1350,40,52,72),event(1700,50,54,77),event(2000,100,55,65)];
 assert([replace[@"placements"][0][@"notes"] isEqual:expected]&&[old[@"notes"] count]==3);
 // A silence in the middle of a punched note preserves both sides.
 begin();note(10,20,68,72);assert(tape.finish(clock.frame(100)));
 replace=TakeMerge::lane(row,tape,1200,100,0,0,false);
 check(replace);
 expected=@[event(100,200,50,94),event(1100,100,52,85),event(1210,20,68,72),
            event(1300,280,52,85),event(1800,300,55,65)];
 assert([replace[@"placements"][0][@"notes"] isEqual:expected]);
 // Later takes leave earlier placements intact. Last pass velocity wins.
 begin();note(0,30,50,44);note(3840,60,50,70);assert(tape.finish(clock.frame(3900)));
 overdub=TakeMerge::lane(row,tape,30820,3900,30720,34560,true);
 check(overdub);
 assert([overdub[@"placements"] count]==2&&[overdub[@"placements"][0][@"notes"] isEqual:old[@"notes"]]);
 assert([overdub[@"placements"][1][@"notes"][0] isEqual:event(100,60,50,70)]);
 // A held note crossing the wrap keeps its head and tail. Preserve
 // identity, color and all untouched placements around the new clip.
 NSDictionary *a=@{@"id":@"a",@"name":@"First",@"startTick":@0,@"bars":@1,@"notes":@[],@"enabled":@YES};
 NSDictionary *b=@{@"id":@"b",@"name":@"Third",@"color":@"#337744",@"startTick":@7680,@"bars":@1,@"notes":@[],@"enabled":@YES};
 NSDictionary *placed=@{@"name":@"Keys",@"clip":@{@"enabled":@YES,@"loop":@NO,@"bars":@3,@"placements":@[a,b]}};
 begin();note(0,120,65,65);assert(tape.finish(clock.frame(120)));
 overdub=TakeMerge::lane(placed,tape,11460,120,3840,11520,true);
 check(overdub);
 NSArray *parts=overdub[@"placements"];
 assert(parts.count==3&&[parts[0] isEqual:a]&&[parts[1][@"startTick"] intValue]==3840);
 assert([parts[1][@"notes"][0] isEqual:event(0,60,65,65)]);
 assert([parts[2][@"id"] isEqual:@"b"]&&[parts[2][@"color"] isEqual:b[@"color"]]);
 assert([parts[2][@"notes"][0] isEqual:event(3780,60,65,65)]);
 // Editing one repeated copy leaves its source and the other passes intact.
 NSMutableDictionary *repeat=[a mutableCopy];repeat[@"durationTicks"]=@9600;
 auto repeated=@{@"name":@"Keys",@"clip":@{@"enabled":@YES,@"loop":@NO,@"bars":@3,@"placements":@[repeat]}};
 begin();note(0,120,65,65);assert(tape.finish(clock.frame(120)));
 auto punched=TakeMerge::lane(repeated,tape,3900,120,0,0,true);
 check(punched);
 parts=punched[@"placements"];
 assert(parts.count==3&&[parts[0][@"notes"] count]==0&&[parts[2][@"notes"] count]==0);
 assert([parts[1][@"notes"][0] isEqual:event(60,120,65,65)]&&midiDurationTicks(parts[2])==1920);
 // Loop on an empty destination produces one editable placement.
 begin();note(10,40,55,114);note(4040,80,65,110);assert(tape.finish(clock.frame(4300)));
 overdub=TakeMerge::lane(@{@"name":@"New"},tape,3840,4300,3840,7680,true);
 check(overdub);
 parts=overdub[@"placements"];
 assert(parts.count==1&&[parts[0][@"startTick"] intValue]==3840&&[parts[0][@"notes"] count]==2);
 // Recording past the end of a clip creates the next placement.
 auto after=TakeMerge::lane(row,tape,29600,4300,0,0,true);
 check(after);assert([after[@"placements"] count]==2&&[old[@"notes"] count]==3);
 bool refused=false;
 // A running eight-bar pattern can join capture at an arbitrary tick.
 begin();note(0,96,60,91);note(30720,120,60,107);assert(tape.finish(clock.frame(30960)));
 overdub=TakeMerge::lane(row,tape,656,30960,0,30720,true);
 check(overdub);
 assert([overdub[@"bars"] intValue]==8&&![overdub[@"loop"] boolValue]&&[overdub[@"placements"][0][@"id"] isEqual:@"original"]);
 assert([overdub[@"placements"][0][@"notes"][1] isEqual:event(656,120,60,107)]);
 // Three complete turns including a silent tail. No orphan blank clip.
 begin();note(0,60,60,80);assert(tape.finish(clock.frame(3000)));
 assert(!TakeMerge::lane(@{@"name":@"New"},tape,4500,3000,4500,5500,false));
 NSMutableDictionary *disabled=[old mutableCopy];disabled[@"enabled"]=@NO;
 refused=false;
 @try{TakeMerge::lane(@{@"clip":disabled},tape,0,3000,0,0,true);}
 @catch(NSException *){refused=true;}
 assert(refused);
 NSMutableArray *dense=[NSMutableArray array];
 for(int i=0;i<256;i++)[dense addObject:event(i*10,5,38,97)];
 NSMutableDictionary *full=[old mutableCopy];full[@"notes"]=dense;
 refused=false;
 @try{TakeMerge::lane(@{@"clip":full},tape,0,3000,0,0,true);}
 @catch(NSException *){refused=true;}
 assert(refused&&dense.count==256);
 puts("PASS: MIDI overdub, latest pass replacement, wrap, punch boundaries and stable placement identity");
}

static void checkTakeSegments(){
 checkTakeMerge();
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
static void checkAudioRecording(NSString *dir,NSString *sample){
 auto cmd=[](NSString *op){return @{@"op":op,@"revision":revision()};};
 auto async=[&](NSString *op){finishOperation(beginOperation(cmd(op)));};
 auto arm=[](NSString *key){
  success(@{@"op":@"track-arm",@"track":key,@"revision":revision(),@"armed":@YES,@"additive":@YES});
 };
 auto render=[](){
  float l[512],r[512];
  struct {UInt32 count;AudioBuffer ch[2];} out={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
  assert(!engine.mixTracks(nullptr,nullptr,512,(AudioBufferList*)&out));
  return std::make_pair(l[12],r[12]);
 };
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *music=engine.project.selected;
 // Inject a known stereo transient into the otherwise silent fixture.
 engine.current()->sample.pcm[24]=.5f;
 engine.current()->sample.pcm[25]=-.25f;
 success(@{@"op":@"track-mix",@"track":music,@"loop":@YES,@"revision":revision()});
 NSString *path=[dir stringByAppendingPathComponent:@"audio-test.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"path":path,@"revision":revision()}));
 auto add=[&](){
  success(cmd(@"audio-add"));
  NSString *track=engine.project.selected;
  assert([trackState(track)[@"audioLane"] boolValue]);
  arm(track);
  rejected(@{@"op":@"audio-route",@"track":track,@"revision":revision(),@"source":@"resample",@"monitor":@"in"},@"invalid_request");
  success(@{@"op":@"audio-route",@"track":track,@"revision":revision(),@"source":@"resample",@"monitor":@"off"});
  return track;
 };
 NSString *a=add(),*b=add();
 success(@{@"op":@"seek",@"tick":@0});
 async(@"record-start");
 auto transient=render();render();
 assert(transient.first>0&&transient.second<0);
 rejected(cmd(@"project-save"),@"busy");
 assert([success(@{@"op":@"record-state"})[@"recording"][@"frames"] intValue]==1024);
 async(@"record-stop");
 NSDictionary *take=success(@{@"op":@"record-take"})[@"take"];
 assert([take[@"kind"] isEqual:@"audio"]&&[take[@"frames"] intValue]==1024);
 NSString *wav=take[@"files"][0][@"path"];
 assert([wav isEqual:take[@"files"][1][@"path"]]&&[NSFileManager.defaultManager fileExistsAtPath:wav]);
 for(NSString *key in @[a,b]){
  NSDictionary *region=trackState(key)[@"regions"][0];
  assert([region[@"lengthFrames"] intValue]==1024&&[region[@"source"] isEqual:wav]);
 }
 success(cmd(@"project-undo"));
 for(NSString *key in @[a,b])assert(trackState(key)[@"regions"]==NSNull.null);
 success(cmd(@"project-redo"));
 async(@"record-start");render();success(cmd(@"record-cancel"));
 assert(!recording&&[trackState(a)[@"regions"] count]==1);
 // A competing user edit must survive, including on the other destination.
 async(@"record-start");render();
 NSString *region=trackState(b)[@"regions"][0][@"id"];
 success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[
   @{@"action":@"rename",@"track":b,@"region":region,@"name":@"Keep this"}]});
 auto conflict=finishOperation(beginOperation(cmd(@"record-stop")),false);
 assert([conflict[@"code"] isEqual:@"conflict"]&&hasPendingTake());
 auto pendingMedia=resources();
 assert([pendingMedia[@"hasPendingTake"] boolValue]&&[pendingMedia[@"pendingOnly"][@"assets"] isEqual:@1]);
 assert([trackState(a)[@"regions"] count]==1&&[trackState(b)[@"regions"][0][@"name"] isEqual:@"Keep this"]);
 success(@{@"op":@"record-commit",@"revision":revision(),@"startTick":@3840});
 auto committedMedia=resources();
 assert(![committedMedia[@"hasPendingTake"] boolValue]&&[committedMedia[@"pendingOnly"][@"assets"] isEqual:@0]);
 assert([committedMedia[@"total"] isEqual:pendingMedia[@"total"]]);
 assert([trackState(a)[@"regions"] count]==2);
 success(cmd(@"project-undo"));
 async(@"project-save");
 finishOperation(beginOperation(@{@"op":@"project-open",@"path":path,@"revision":revision(),@"discard":@YES}));
 assert([trackState(a)[@"regions"][0][@"source"] isEqual:wav]);
 success(@{@"op":@"track-mix",@"track":a,@"solo":@YES,@"gain":@1,@"revision":revision()});
 success(@{@"op":@"seek",@"tick":@0});
 success(@{@"op":@"play"});
 assert(render()==transient);
 success(@{@"op":@"stop"});
 arm(a);
 auto failure=finishOperation(beginOperation(cmd(@"record-start")),false);
 assert([failure[@"code"] isEqual:@"audio_unavailable"]&&!recording);
 // Drive the real writer faster than wall time, allowing the disk thread to drain.
 success(@{@"op":@"audio-route",@"revision":revision(),@"track":a,@"source":@"resample",@"monitor":@"off"});
 success(@{@"op":@"track-mix",@"revision":revision(),@"track":a,@"solo":@NO});
 // Put a transient at the actual seek target, independent of any loop.
 unsigned hz=unsigned(rate),index=2*(121*hz+12);
 auto &pcm=engine.voices[0]->sample.pcm;
 pcm.resize(index+2);
 pcm[index]=.5f;
 pcm[index+1]=-.25f;
 success(@{@"op":@"seek",@"tick":@0});
 async(@"record-start");
 for(unsigned i=0;i<(hz*123+511)/512;i++){
  render();
  if(i%96==95)usleep(12000);
 }
 async(@"record-stop");
 success(@{@"op":@"pause"});
 assert([success(@{@"op":@"record-take"})[@"take"][@"frames"] unsignedIntValue]>=123*hz);
 NSDictionary *row=trackState(a);
 NSString *longPath=row[@"regions"][0][@"source"];
 assert([row[@"streams"][longPath][@"direct"] boolValue]);
 assert([resources()[@"live"][@"temporaryBytes"] isEqual:@0]);
 assert([resources()[@"live"][@"streamDescriptors"] isEqual:@2]);
 NSDictionary *stem=@{@"id":@"long",@"name":@"Long",@"source":longPath,@"gain":@1,@"pan":@0,@"mute":@NO,@"solo":@NO,
  @"regions":@[@{@"startTick":@0,@"durationTicks":@1920,@"startFrame":@0,@"lengthFrames":@(hz),@"sourceOffsetFrames":@(121*hz)}]};
 NSDictionary *doc=@{@"sampleRate":@(hz),@"bpm":@120,@"ppq":@960,@"loopTicks":@1920,@"loopFrames":@(hz),@"tracks":@[stem]};
 auto imported=importRegions([NSJSONSerialization dataWithJSONObject:doc options:0 error:nil]);
 assert([imported.tracks[0][@"source"] isEqual:audioLaneSource]);
 assert([imported.tracks[0][@"regions"][0][@"source"] isEqual:longPath]);
 success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[
   @{@"action":@"split",@"track":a,@"region":row[@"regions"][0][@"id"],@"atFrame":@(hz*121)}]});
 success(cmd(@"project-undo"));
 success(cmd(@"project-redo"));
 async(@"project-save");
 finishOperation(beginOperation(@{@"op":@"project-open",@"path":path,@"revision":revision(),@"discard":@YES}));
 assert([trackState(a)[@"regions"][1][@"sourceOffsetFrames"] unsignedIntValue]==121*hz);
 success(@{@"op":@"track-mix",@"track":a,@"solo":@YES,@"gain":@1,@"revision":revision()});
 assert(engine.transport.playFrom(121*hz));
 auto played=render();
 for(int i=0;i<100&&played.first==0;i++){usleep(1000);played=render();}
 assert(played==transient);
 assert([trackState(a)[@"streams"][longPath][@"misses"] intValue]==0);
 success(@{@"op":@"stop"});
 puts("PASS: 123-second take, split beyond two minutes, undo, redo, save, reopen and streamed stereo replay");
 puts("PASS: audio lane routing, recording, shared resampling, cancellation, multitrack undo, save, reopen and disabled input");
}
