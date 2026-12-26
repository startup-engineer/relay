// Exercise the same main-thread commands as IPC without starting a host or devices.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
#include "../Sources/Relay/ArrangementRange.h"

static void writeSilence(NSString *path,unsigned seconds=1){
 AudioStreamBasicDescription fmt={48000,kAudioFormatLinearPCM,
   kAudioFormatFlagIsSignedInteger|kAudioFormatFlagIsPacked,4,1,4,2,16,0};
 AudioFileID file=nullptr;
 check(AudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],kAudioFileWAVEType,&fmt,0,&file),@"Create fixture");
 std::vector<int16_t> samples(48000*2*seconds);
 UInt32 bytes=UInt32(samples.size()*sizeof(int16_t));
 check(AudioFileWriteBytes(file,false,0,&bytes,samples.data()),@"Write fixture");
 check(AudioFileClose(file),@"Close fixture");
}

static NSDictionary *request(NSDictionary *q){
 NSDictionary *r=externalCommand(q);
 assert([r isKindOfClass:NSDictionary.class]&&[NSJSONSerialization isValidJSONObject:r]);
 return r;
}
static NSDictionary *success(NSDictionary *q){
 NSDictionary *r=request(q);
 if(r[@"error"])NSLog(@"Unexpected failure for %@: %@",q,r);
 assert(!r[@"error"]);
 return r;
}
static void checkError(NSDictionary *r){
 assert([r[@"error"] isKindOfClass:NSString.class]&&[r[@"error"] length]);
 assert([r[@"code"] isKindOfClass:NSString.class]&&[r[@"code"] length]);
}
static NSDictionary *projectState(){
 NSDictionary *r=success(@{@"op":@"project"});
 assert([r[@"revision"] isKindOfClass:NSString.class]&&[r[@"revision"] length]);
 assert([r[@"tracks"] isKindOfClass:NSArray.class]);
 return r;
}
static NSString *revision(){return projectState()[@"revision"];}
static NSDictionary *resources(){
 auto before=projectRevision();
 auto result=success(@{@"op":@"resources"});
 assert([before isEqual:result[@"revision"]]&&[before isEqual:projectRevision()]);
 for(NSString *key in result[@"total"]){
  uint64_t sum=0;
  for(NSString *bucket in @[@"live",@"pendingOnly",@"historyOnly",@"clipboardOnly"])
   sum+=[result[bucket][key] unsignedLongLongValue];
  assert([result[@"total"][key] unsignedLongLongValue]==sum);
 }
 return result;
}
static NSDictionary *trackState(NSString *key){
 return success(@{@"op":@"track",@"track":key});
}
static NSDictionary *beginOperation(NSDictionary *q){
 NSDictionary *r=success(q);
 assert(r[@"operation"]&&[r[@"status"] isEqual:@"pending"]);
 return r;
}
// Poll on the main run loop so background decode and installation can complete.
static NSDictionary *finishOperation(NSDictionary *r,bool expected=true){
 NSDictionary *poll=@{@"op":@"operation",@"operation":r[@"operation"]};
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
 do{
  assert([deadline timeIntervalSinceNow]>0);
  [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
  r=request(poll);
 }while([r[@"status"] isEqual:@"pending"]);
 if(expected){
  if(![r[@"status"] isEqual:@"succeeded"])NSLog(@"Unexpected operation failure: %@",r);
  assert([r[@"status"] isEqual:@"succeeded"]&&!r[@"error"]);
 }else{
  assert([r[@"status"] isEqual:@"failed"]);
  checkError(r);
 }
 assert([request(poll)[@"status"] isEqual:r[@"status"]]);
 return r;
}
static void rejected(NSDictionary *q,NSString *code=nil){
 NSString *before=revision();
 NSDictionary *r=request(q);
 if(r[@"operation"]&&[r[@"status"] isEqual:@"pending"])r=finishOperation(r,false);
 else checkError(r);
 if(code)assert([r[@"code"] isEqual:code]);
 assert([revision() isEqual:before]);
}
static NSDictionary *addSample(NSString *path){
 return @{@"op":@"track-add",@"kind":@"sample",@"source":path,@"revision":revision()};
}

#include "audio-drop.mm"

static void checkConflicts(NSString *dir,NSString *sample){
 rejected(@{},@"invalid_request");
 rejected(@{@"op":NSNull.null},@"invalid_request");
 rejected(@{@"op":@"unsupported"},@"unknown_command");
 rejected(@{@"op":@"track",@"track":@"missing"},@"not_found");
 rejected(@{@"op":@"project-open",@"revision":revision(),@"path":@42},@"invalid_request");
 rejected(@{@"op":@"operation",@"operation":@"missing"},@"not_found");
 rejected(@{@"op":@"track-add",@"kind":@"sample",@"source":sample});
 NSString *bad=[dir stringByAppendingPathComponent:@"corrupt.wav"];
 assert([@"invalid audio" writeToFile:bad atomically:YES encoding:NSUTF8StringEncoding error:nil]);
 NSMutableDictionary *badSample=[addSample(bad) mutableCopy];
 badSample[@"client"]=@"loader";
 rejected(badSample);
 NSDictionary *last=success(@{@"op":@"control-state"})[@"last"];
 assert([last[@"status"] isEqual:@"failed"]&&[last[@"client"] isEqual:@"loader"]&&!last[@"source"]);
 rejected(@{@"op":@"track-add",@"kind":@"instrument",@"source":@"",@"revision":revision()});
 rejected(@{@"op":@"project-save",@"revision":revision()});
 assert([projectState()[@"tracks"] count]==0);

 NSDictionary *pending=beginOperation(addSample(sample));
 assert([request(@{@"op":@"operation",@"operation":pending[@"operation"]})[@"status"] isEqual:@"pending"]);
 rejected(addSample(sample),@"busy");
 success(@{@"op":@"ui",@"action":@"fit",@"client":@"arranger"});
 NSDictionary *newer=success(@{@"op":@"control-state"})[@"last"];
 assert([newer[@"client"] isEqual:@"arranger"]);
 // FIFO on the main queue puts this after worker launch and before installation.
 __block NSString *edited=nil;
 dispatch_async(dispatch_get_main_queue(),^{
  assert(loadingSamples);
  changed(@"Simulate a local edit before import completes");
  edited=revision();
 });
 assert([finishOperation(pending,false)[@"code"] isEqual:@"conflict"]);
 assert([success(@{@"op":@"control-state"})[@"last"] isEqual:newer]);
 assert([revision() isEqual:edited]&&[projectState()[@"tracks"] count]==0);
 puts("PASS: invalid requests, decode failure, overlapping import and UI edit during import");
}

static void checkSampler(NSString *key){
 auto initial=engine.project.document;
 NSString *before=revision();
 success(@{@"op":@"track-rename",@"track":key,@"revision":before,@"name":@"Test slices"});
 rejected(@{@"op":@"track-remove",@"track":key,@"revision":before},@"conflict");
 rejected(@{@"op":@"track-rename",@"track":key,@"revision":revision(),@"name":@"  "},@"invalid_request");
 rejected(@{@"op":@"track-mix",@"track":key,@"revision":revision(),@"gain":@YES},@"invalid_request");
 rejected(@{@"op":@"track-mix",@"track":key,@"revision":revision(),@"solo":@1},@"invalid_request");
 rejected(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),@"cuts":NSNull.null},@"invalid_request");
 rejected(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),@"divisions":@2,@"cuts":@[@0,@1]},@"invalid_request");
 assert([trackState(key)[@"name"] isEqual:@"Test slices"]);
 success(@{@"op":@"track-mix",@"client":@"mix",@"track":key,@"revision":revision(),@"gain":@0.25,
   @"pan":@(-0.5),@"mute":@YES,@"solo":@YES,@"loop":@YES});
 NSDictionary *mix=trackState(key);
 assert([mix[@"gain"] floatValue]==0.25f&&[mix[@"pan"] floatValue]==-0.5f);
 assert([mix[@"mute"] boolValue]&&[mix[@"solo"] boolValue]&&[mix[@"loop"] boolValue]);
 rejected(@{@"op":@"track-mix",@"track":key,@"revision":revision(),@"gain":@0.75,@"pan":@2});
 assert([trackState(key)[@"gain"] floatValue]==0.25f);
 success(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),@"divisions":@4});
 assert([trackState(key)[@"cuts"] count]==5);
 NSArray *cuts=@[@0,@0.125,@0.75,@1];
 success(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),
   @"cuts":cuts,@"rootKey":@48,@"choke":@YES});
 rejected(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),
   @"cuts":@[@0,@0.7,@0.5,@1],@"choke":@NO});
 rejected(@{@"op":@"sampler-set",@"track":key,@"revision":revision(),@"rootKey":@127});
 NSDictionary *edited=trackState(key);
 assert([edited[@"cuts"] isEqual:cuts]&&[edited[@"rootKey"] intValue]==48&&[edited[@"choke"] boolValue]);
 NSString *viewRevision=revision();
 success(@{@"op":@"sampler-preview",@"track":key,@"revision":revision(),@"slice":@0});
 assert([revision() isEqual:viewRevision]);
 rejected(@{@"op":@"sampler-preview",@"track":key,@"revision":revision(),@"slice":@3});
 auto final=engine.project.document;
 auto replay=[](NSString *op){
  return success(@{@"op":op,@"revision":revision()});
 };
 replay(@"project-undo");
 assert(engine.voices[0]->slices.count==4&&!engine.voices[0]->sampler->choke);
 auto state=replay(@"project-undo");
 assert([state[@"undoKind"] isEqual:@"mix"]&&[state[@"undoClient"] isEqual:@"mix"]);
 replay(@"project-undo");
 replay(@"project-undo");
 assert([initial isEqual:engine.project.document]);
 for(int i=0;i<4;i++)replay(@"project-redo");
 assert([final isEqual:engine.project.document]);
 assert(engine.voices[0]->sampler->choke&&engine.voices[0]->slices.count==3&&engine.voices[0]->playing);
 auto depth=history.undo.count;
 NSObject *gesture=[NSObject new];
 for(unsigned k=0;k<100;k++)applyMix(0,@{@"pan":@(k*.01)},{nil,nil,false,gesture});
 assert(history.undo.count==depth+1);
 replay(@"project-undo");
 assert([final isEqual:engine.project.document]&&engine.voices[0]->mix.pan==-0.5f);
 puts("PASS: exact mixer, sampler and rename replay, attribution and one action per gesture");
}

// Drive the actual Python client through the same mailbox in this process.
// No session timer, audio device, incremental host startup or live lock.
static void checkExternalControl(){
 auto last=[](){return success(@{@"op":@"control-state"})[@"last"];};
 NSString *before=revision();
 auto api=success(@{@"op":@"commands"});
 assert([api[@"commands"] containsObject:@"resources"]&&[api[@"fields"][@"resources"] isEqual:@[]]);
 assert(![api[@"requiresRevision"] containsObject:@"resources"]&&![api[@"async"] containsObject:@"resources"]);
 rejected(@{@"op":@"resources",@"path":@"/unsupported"});
 assert([api[@"commands"] containsObject:@"control-state"]&&api[@"client"][@"pattern"]);
 for(id client in @[@"",@"bad name",@"a\n",NSNull.null,@1,@"-oops",[@"a" stringByPaddingToLength:49 withString:@"b" startingAtIndex:0]])
  rejected(@{@"op":@"ui",@"action":@"fit",@"client":client},@"invalid_request");
 rejected(@{@"op":@"ui",@"action":@"state",@"client":@"test",@"bogus":@1},@"invalid_request");
 assert(last()==NSNull.null);
 auto pan=beginOperation(@{@"op":@"ui",@"action":@"pan",@"tick":@960,@"duration":@500,@"client":@"Arrange-1"});
 assert([pan[@"client"] isEqual:@"Arrange-1"]&&[last()[@"status"] isEqual:@"pending"]);
 cancelMotion(ruler);
 auto cancelled=success(@{@"op":@"operation",@"operation":pan[@"operation"],@"client":@"observer"});
 assert([cancelled[@"client"] isEqual:@"Arrange-1"]&&[cancelled[@"status"] isEqual:@"cancelled"]);
 NSDictionary *event=last();
 assert([event[@"client"] isEqual:@"Arrange-1"]&&[event[@"command"] isEqual:@"ui"]&&[event[@"action"] isEqual:@"pan"]);
 assert([event[@"status"] isEqual:@"cancelled"]&&[event[@"acceptedAtMs"] longLongValue]>0);
 success(@{@"op":@"ui",@"action":@"state",@"client":@"observer"});
 rejected(@{@"op":@"project-new",@"revision":@"stale",@"client":@"other"},@"conflict");
 desktopCommand(@{@"op":@"ui",@"action":@"fit"});
 assert([last() isEqual:event]);
 success(@{@"op":@"ui",@"action":@"pan",@"tick":@0});
 assert(last()[@"client"]==NSNull.null&&[last()[@"status"] isEqual:@"succeeded"]);
 assert([before isEqual:revision()]);
 puts("PASS: desktop attribution, cancellation, local action isolation, validation and anonymous commands");
}

static void checkClient(NSString *dir){
 int fd=open(local(@"host.lock").fileSystemRepresentation,O_RDWR|O_CREAT|O_CLOEXEC,0600);
 assert(fd>=0&&!flock(fd,LOCK_EX|LOCK_NB));
 auto call=[](NSArray *args){
  NSTask *task=[NSTask new];
  task.executableURL=[NSURL fileURLWithPath:[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"relay"]];
  NSMutableDictionary *env=[NSProcessInfo.processInfo.environment mutableCopy];env[@"RELAY_HOME"]=root;
  task.environment=env;task.arguments=args;
  NSPipe *pipe=[NSPipe pipe];task.standardOutput=pipe;
  assert([task launchAndReturnError:nil]);
  NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:8];
  while(task.running){
   assert(limit.timeIntervalSinceNow>0);
   processRequest(externalCommand);
   [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
  }
  NSData *data=pipe.fileHandleForReading.readDataToEndOfFile;
  NSDictionary *r=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  assert(!task.terminationStatus&&r&&!r[@"error"]);
  return r;
 };
 auto state=call(@[@"project"]);
 assert([state[@"revision"] isEqual:revision()]);
 auto receipt=call(@[@"--client",@"writer.1",@"project-save-as",state[@"revision"],[dir stringByAppendingPathComponent:@"client.relayproject"]]);
 assert([receipt[@"status"] isEqual:@"pending"]);
 assert([receipt[@"client"] isEqual:@"writer.1"]);
 auto done=call(@[@"--client",@"reader",@"wait",receipt[@"operation"]]);
 assert([done[@"status"] isEqual:@"succeeded"]&&[done[@"client"] isEqual:@"writer.1"]);
 NSDictionary *last=call(@[@"control-state"])[@"last"];
 assert([last[@"command"] isEqual:@"project-save-as"]&&[last[@"client"] isEqual:@"writer.1"]);
 assert([last[@"status"] isEqual:@"succeeded"]&&!last[@"path"]);
 close(fd);
 puts("PASS: real relay CLI through isolated desktop mailbox, async Save As and wait");
}

static void checkProjectLease(NSString *dir){
 auto a=[dir stringByAppendingPathComponent:@"writer.relayproject"];
 auto b=[dir stringByAppendingPathComponent:@"copy.relayproject"];
 auto alias=[dir stringByAppendingPathComponent:@"alias.relayproject"];
 auto hard=[dir stringByAppendingPathComponent:@"hard.relayproject"];
 auto locked=[](NSString *path){
  int fd=open(path.fileSystemRepresentation,O_RDONLY);
  assert(fd>=0);
  bool busy=flock(fd,LOCK_EX|LOCK_NB)!=0;
  if(busy)assert(errno==EWOULDBLOCK);
  close(fd);
  return busy;
 };
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":a}));
 assert(!symlink(a.fileSystemRepresentation,alias.fileSystemRepresentation));
 assert(!link(a.fileSystemRepresentation,hard.fileSystemRepresentation));
 assert(locked(a)&&locked(alias)&&locked(hard));
 finishOperation(beginOperation(@{@"op":@"project-save",@"revision":revision()}));
 assert(locked(a)&&locked(alias)&&!locked(hard));
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":b}));
 assert(!locked(a)&&locked(b));
 {
  auto other=ProjectFile::acquire(a);
  rejected(@{@"op":@"project-open",@"revision":revision(),@"path":alias},@"project_in_use");
  assert([currentPath isEqual:b]&&locked(b));
  @try{ProjectSave save;save.stage(alias,engine.projectData(),currentFile,nil,false);assert(false);}
  @catch(NSException *e){assert([e.userInfo[@"code"] isEqual:@"project_in_use"]);}
 }
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":alias}));
 assert(locked(a)&&!locked(b));
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":a}));
 assert(locked(alias));
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision()}));
 assert(!locked(a));
 puts("PASS: project leases, aliases, atomic replacement, failed opens and release on Save As or New");
}

// Force the output barrier in the isolated desktop harness. No hardware calls.
static void checkRestartFailure(NSString *dir,NSString *sample){
 auto prior=currentPath;
 auto original=[NSData dataWithContentsOfFile:prior];
 assert(original.length&&engine.voices.size()==0&&!output);
 auto dest=[dir stringByAppendingPathComponent:@"recovery.relayproject"];
 auto next=[RelayProject new];
 [next add:sample kind:@"sample"];[next add:sample kind:@"sample"];
 assert([next.document writeToFile:dest atomically:YES]);
 NSString *key=next.selected;
 NSString *before=revision();
 auto open=@{@"op":@"project-open",@"revision":before,@"path":dest};
 auto fail=[](AudioUnit)->OSStatus{return kAudio_ParamError;};
 auto ok=[](AudioUnit)->OSStatus{return noErr;};
 output=reinterpret_cast<AudioUnit>(&engine);
 engine.audio.stop=fail;
 engine.audio.start=fail;
 auto retry=[&]{
  auto failed=success(@{@"op":@"play"});
  assert(![failed[@"audio"] boolValue]&&![failed[@"running"] boolValue]);
  assert([failed[@"audioRestartError"] intValue]==kAudio_ParamError);
  engine.audio.start=ok;
  auto playing=success(@{@"op":@"play"});
  assert([playing[@"audio"] boolValue]&&[playing[@"running"] boolValue]);
  assert([playing[@"audioRestartError"] intValue]==noErr);
  engine.audio.start=fail;
 };
 {
  RenderAccess::Claim callback(renderAccess);
  assert(callback);
  rejected(open);
  assert([currentPath isEqual:prior]&&engine.voices.size()==0&&engine.audio.available());
  engine.audio.stop=ok;
  auto receipt=finishOperation(beginOperation(open));
  assert([receipt[@"audioRestartError"] intValue]==kAudio_ParamError);
  assert([receipt[@"path"] isEqual:dest]&&[receipt[@"revision"] isEqual:revision()]);
 }
 auto state=projectState();
 assert(![revision() isEqual:before]&&[currentPath isEqual:dest]&&!dirty);
 assert([savedBytes isEqual:[NSData dataWithContentsOfFile:dest]]&&[savedSelection isEqual:key]);
 assert([state[@"tracks"] count]==2&&![state[@"audio"] boolValue]);
 rejected(@{@"op":@"track-remove",@"track":key,@"revision":before},@"conflict");
 rejected(@{@"op":@"capture",@"seconds":@1});
 retry();
 before=revision();
 {
  RenderAccess::Claim callback(renderAccess);
  success(@{@"op":@"track-move",@"track":key,@"revision":before,@"index":@0});
 }
 assert(dirty&&![revision() isEqual:before]&&engine.selected()==0&&!engine.audio.available());
 assert([studio save:nil]&&!dirty);
 assert([[NSDictionary dictionaryWithContentsOfFile:dest][@"tracks"][0][@"id"] isEqual:key]);
 assert([[NSData dataWithContentsOfFile:prior] isEqual:original]);
 retry();
 before=revision();
 {
  RenderAccess::Claim callback(renderAccess);
  success(@{@"op":@"track-remove",@"track":key,@"revision":before});
 }
 assert(dirty&&![revision() isEqual:before]&&engine.voices.size()==1&&!engine.audio.available());
 finishOperation(beginOperation(@{@"op":@"project-save",@"revision":revision()}));
 assert([[NSDictionary dictionaryWithContentsOfFile:dest][@"tracks"] count]==1);
 assert([[NSData dataWithContentsOfFile:prior] isEqual:original]);
 retry();
 before=revision();
 {
  RenderAccess::Claim callback(renderAccess);
  finishOperation(beginOperation(@{@"op":@"project-new",@"revision":before}));
 }
 assert(!currentPath&&!savedBytes&&!dirty&&![revision() isEqual:before]&&!engine.audio.available());
 rejected(@{@"op":@"project-save",@"revision":revision()});
 output=nullptr;engine.audio=GraphOutput{};
 puts("PASS: stop failure preserves state, restart failure commits open/move/remove/new, GUI and CLI save safely, Play retries");
}

static void checkMidiLane(NSString *track){
 auto edit=[&](NSDictionary *fields){
  NSMutableDictionary *command=[fields mutableCopy];
  [command addEntriesFromDictionary:@{@"op":@"midi-edit",@"track":track,@"revision":revision()}];
  return command;
 };
 auto add=edit(@{@"action":@"add",@"id":@"a",@"startTick":@0});
 auto result=success(add);
 assert([result[@"version"] intValue]==4);
 rejected(add,@"conflict");
 success(edit(@{@"action":@"duplicate",@"id":@"a",@"newId":@"b",@"startTick":@7680}));
 auto before=revision();
 rejected(edit(@{@"action":@"move",@"id":@"b",@"startTick":@1}));
 rejected(edit(@{@"action":@"update",@"id":@"a",@"bars":@3}));
 rejected(edit(@{@"action":@"lane",@"bars":@2}));
 rejected(edit(@{@"action":@"lane",@"loop":@YES}));
 for(id duration in @[@0,@-1,@YES,@1.5,@"12",@7681])
  rejected(edit(@{@"action":@"update",@"id":@"a",@"durationTicks":duration}));
 rejected(@{@"op":@"regions-undo",@"revision":revision()},@"empty_history");
 assert([before isEqual:revision()]);
 success(edit(@{@"action":@"update",@"id":@"a",@"durationTicks":@7680}));
 assert(midiDurationTicks(trackState(track)[@"clip"][@"placements"][0])==7680);
 success(edit(@{@"action":@"move",@"id":@"b",@"startTick":@11520}));
 success(edit(@{@"action":@"update",@"id":@"b",@"name":@"Later",@"enabled":@NO}));
 success(edit(@{@"action":@"lane",@"bars":@32,@"loop":@NO}));
 NSDictionary *lane=trackState(track)[@"clip"];
 assert([lane[@"placements"] count]==2&&[lane[@"bars"] intValue]==32&&![lane[@"loop"] boolValue]);
 assert([lane[@"placements"][0][@"enabled"] boolValue]&&[lane[@"placements"][1][@"name"] isEqual:@"Later"]);
 success(edit(@{@"action":@"delete",@"id":@"b"}));
 success(@{@"op":@"midi-undo",@"revision":revision()});
 assert([trackState(track)[@"clip"] isEqual:lane]);
 puts("PASS: MIDI lane edits, rollback, independent placements and undo");
}
static void checkProject(NSString *dir,NSString *sample){
 NSString *path=[dir stringByAppendingPathComponent:@"round trip.relayproject"];
 finishOperation(beginOperation(addSample(sample)));
 NSString *first=projectState()[@"selected"];
 assert([trackState(first)[@"source"] isEqual:sample]&&[trackState(first)[@"kind"] isEqual:@"sample"]);
 checkSampler(first);
 checkMidiLane(first);
 finishOperation(beginOperation(addSample(sample)));
 NSString *second=projectState()[@"selected"];
 assert(![first isEqual:second]);
 success(@{@"op":@"track-move",@"track":second,@"revision":revision(),@"index":@0});
 assert([projectState()[@"selected"] isEqual:second]);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([engine.project.tracks[0][@"id"] isEqual:first]&&[engine.project.selected isEqual:second]);
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert([engine.project.tracks[0][@"id"] isEqual:second]&&[engine.project.selected isEqual:second]);
 NSArray *rows=projectState()[@"tracks"];
 assert(rows.count==2&&[rows[0][@"id"] isEqual:second]&&[rows[1][@"id"] isEqual:first]);
 rejected(@{@"op":@"track-move",@"track":first,@"revision":revision(),@"index":@2});
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":path}));
 assert([activity.stringValue isEqual:@"Project saved"]&&[projectState()[@"path"] isEqual:path]);
 assert([projectState()[@"path"] isEqual:path]&&![projectState()[@"dirty"] boolValue]);
 NSData *saved=[NSData dataWithContentsOfFile:path];
 assert(saved.length);
 success(@{@"op":@"track-remove",@"track":second,@"revision":revision()});
 assert([projectState()[@"dirty"] boolValue]&&[projectState()[@"tracks"] count]==1);
 assert([history.undo.lastObject.kind isEqual:@"track"]&&!history.redo.count);
 rejected(@{@"op":@"project-new",@"revision":revision()},@"unsaved");
 rejected(@{@"op":@"project-open",@"revision":revision(),@"path":path},@"unsaved");
 rejected(@{@"op":@"project-save-as",@"revision":revision(),@"path":path},@"exists");
 assert([saved isEqual:[NSData dataWithContentsOfFile:path]]);
 finishOperation(beginOperation(@{@"op":@"project-save",@"revision":revision()}));
 NSString *old=revision();
 assert(![projectState()[@"dirty"] boolValue]);
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":old}));
 assert([projectState()[@"tracks"] count]==0);
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":path}));
 assert([activity.stringValue isEqual:@""]&&[projectState()[@"path"] isEqual:path]);
 NSDictionary *state=projectState();
 assert([trackState(first)[@"clip"][@"placements"] count]==2);
 assert([state[@"tracks"] count]==1&&[state[@"selected"] isEqual:first]&&![state[@"dirty"] boolValue]);
 rejected(@{@"op":@"track-remove",@"track":first,@"revision":old});
 NSDictionary *restored=trackState(first);
 assert([restored[@"name"] isEqual:@"Test slices"]&&[restored[@"gain"] floatValue]==0.25f);
 assert([restored[@"loop"] boolValue]&&[restored[@"rootKey"] intValue]==48&&[restored[@"choke"] boolValue]);
 NSArray *cuts=@[@0,@0.125,@0.75,@1];
 assert([restored[@"cuts"] isEqual:cuts]);
 // A collaborator replacing the file on disk must not lose their change.
 NSData *external=[@"another writer" dataUsingEncoding:NSUTF8StringEncoding];
 assert([external writeToFile:path atomically:YES]);
 success(@{@"op":@"track-rename",@"revision":revision(),@"track":first,@"name":@"unsaved"});
 rejected(@{@"op":@"project-save",@"revision":revision()},@"file_changed");
 assert([external isEqual:[NSData dataWithContentsOfFile:path]]&&[projectState()[@"dirty"] boolValue]);
 puts("PASS: track identity, move/remove, dirty guards, overwrite protection and sampler recall");
}

// Use the exact mailbox handler in a private directory, without a host or timer.
static void checkPlacement(NSString *dir){
 NSString *path=[dir stringByAppendingPathComponent:@"extra.wav"];
 writeSilence(path);
 auto place=[&](NSString *file,unsigned at){return @{@"op":@"regions-place",@"client":@"fixture",@"revision":revision(),@"path":file,
   @"track":@"t",@"startFrame":@(at),@"sourceOffsetFrames":@100,@"lengthFrames":@12000};};
 auto original=engine.project.document;
 auto before=revision();
 rejected(place(path,12000));
 rejected(place([dir stringByAppendingPathComponent:@"missing.wav"],24000),@"media_error");
 assert([revision() isEqual:before]);
 auto pending=beginOperation(place(path,24000));
 dispatch_async(dispatch_get_main_queue(),^{
  assert(loadingSamples);changed(@"Concurrent desktop edit");
 });
 assert([finishOperation(pending,false)[@"code"] isEqual:@"conflict"]);
 assert([engine.project.document isEqual:original]);
 finishOperation(beginOperation(place(path,24000)));
 finishOperation(beginOperation(place(path,36000)));
 assert([projectState()[@"version"] intValue]==8);
 assert([trackState(@"t")[@"regionSourceFrames"][path] unsignedIntValue]==48000);
 auto &lane=engine.voices[0]->regions;
 assert(lane.sources.count==1&&lane.spans[1].asset==lane.spans[2].asset&&lane.spans[1].asset);
 NSDictionary *row=trackState(@"t")[@"regions"][1];
 assert([row[@"source"] isEqual:path]&&[row[@"sourceOffsetFrames"] intValue]==100);
 auto edit=[&](NSDictionary *change){success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[change]});};
 edit(@{@"action":@"split",@"track":@"t",@"region":row[@"id"],@"atFrame":@30000,@"id":@"half"});
 edit(@{@"action":@"trim",@"track":@"t",@"region":@"half",@"startFrame":@31000});
 assert([trackState(@"t")[@"regions"][2][@"sourceOffsetFrames"] intValue]==7100);
 assert([lastExternalAction()[@"command"] isEqual:@"regions-edit"]);
 success(@{@"op":@"midi-edit",@"revision":revision(),@"client":@"fixture",@"track":@"t",
           @"action":@"add",@"startTick":@0,@"id":@"section"});
 assert([lastExternalAction()[@"client"] isEqual:@"fixture"]);
 NSString *project=[dir stringByAppendingPathComponent:@"mixed.relayproject"];
 assert([engine.project.document writeToFile:project atomically:YES]);
 PreparedProject reopened;
 reopened.read(project,48000);
 engine.stageProject(reopened.staged,reopened.project,&reopened.samples,48000);
 assert([reopened.project.tracks[0][@"clip"][@"placements"][0][@"id"] isEqual:@"section"]);
 success(@{@"op":@"midi-undo",@"revision":revision()});
 assert([projectState()[@"version"] intValue]==8);
 auto &saved=reopened.staged[0]->regions;
 assert(saved.spans.size()==4&&saved.sources.count==1&&saved.spans[2].source==7100);
 assert(saved.spans[2].asset&&saved.spans[1].asset==saved.spans[2].asset&&saved.spans[2].asset==saved.spans[3].asset);
 NSMutableDictionary *legacy=[engine.project.document mutableCopy];legacy[@"version"]=@3;
 assert(![RelayProject read:legacy]);
 edit(@{@"action":@"detach",@"track":@"t"});
 assert(!lane.sources);
 assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
 PreparedProject missing;missing.read(project,48000);
 @try{engine.stageProject(missing.staged,missing.project,&missing.samples,48000);assert(false);}
 @catch(NSException *e){assert([e.reason containsString:path]);}
 for(int j=0;j<5;j++){
  success(@{@"op":@"regions-undo",@"revision":revision()});
  if(!j)assert(lane.sources.count==1&&lane.spans[2].source==7100);
 }
 assert(!lane.sources&&[engine.project.document isEqual:original]);
 assert([projectState()[@"redoClient"] isEqual:@"fixture"]);
 for(int j=0;j<5;j++){
  success(@{@"op":@"project-redo",@"revision":revision()});
  if(!j)assert(lane.sources.count==1&&lane.spans[1].asset);
  if(j==3)assert(lane.sources.count==1&&lane.spans[2].source==7100);
 }
 assert(!lane.sources);
 for(int j=0;j<5;j++)success(@{@"op":@"project-undo",@"revision":revision()});
 assert([engine.project.document isEqual:original]);
 puts("PASS: multiple region sources, failed placement rollback, deduplication, trim, versioning, round trip and offline undo/redo");
}

static void checkHistory(NSString *dir){
 auto step=[](NSString *op){
  auto before=documentRevision;
  auto reply=success(@{@"op":op,@"revision":revision(),@"client":@"reviewer"});
  assert(documentRevision==before+1);
  return reply;
 };
 auto paint=[](NSString *color){
  return success(@{@"op":@"colors-set",@"revision":revision(),@"edits":@[@{@"track":@"t",@"color":color}]});
 };
 auto detach=[](){
  success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[@{@"track":@"t",@"action":@"detach"}]});
 };
 auto original=engine.project.document;
 auto stale=revision();
 detach();
 auto detached=engine.project.document;
 paint(@"#112233");
 NSString *path=[dir stringByAppendingPathComponent:@"history.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":path}));
 auto saved=engine.project.document;
 auto state=success(@{@"op":@"midi-edit",@"track":@"t",@"revision":revision(),@"client":@"arranger",
                      @"action":@"add",@"startTick":@0});
 auto final=engine.project.document;
 assert([state[@"undoClient"] isEqual:@"arranger"]&&[state[@"undoKind"] isEqual:@"midi"]);
 rejected(@{@"op":@"project-undo",@"revision":stale},@"conflict");
 rejected(@{@"op":@"colors-undo",@"revision":revision()},@"empty_history");
 auto undo=step(@"project-undo");
 assert(!dirty&&[saved isEqual:engine.project.document]&&[undo[@"redoClient"] isEqual:@"arranger"]);
 step(@"colors-undo");assert(dirty&&[detached isEqual:engine.project.document]);
 auto cursor=projectState();
 {
  RenderAccess::Claim callback(renderAccess);assert(callback);
  rejected(@{@"op":@"project-undo",@"revision":revision()},@"busy");
 }
 assert(!engine.voices[0]->regions.active&&[engine.project.document isEqual:detached]);
 assert([cursor[@"undoDepth"] isEqual:projectState()[@"undoDepth"]]&&[cursor[@"redoDepth"] isEqual:projectState()[@"redoDepth"]]);
 step(@"project-undo");assert([original isEqual:engine.project.document]);
 success(@{@"op":@"ui",@"action":@"fit"});
 rejected(@{@"op":@"project-redo",@"revision":stale},@"conflict");
 step(@"project-redo");assert(dirty&&[detached isEqual:engine.project.document]);
 step(@"project-redo");assert(!dirty&&[saved isEqual:engine.project.document]);
 auto redo=step(@"project-redo");assert(dirty&&[final isEqual:engine.project.document]&&[redo[@"undoClient"] isEqual:@"arranger"]);
 step(@"midi-undo");
 success(@{@"op":@"track-mix",@"track":@"t",@"revision":revision(),@"gain":@0.35});
 rejected(@{@"op":@"project-redo",@"revision":revision()},@"empty_history");
 step(@"project-undo");step(@"project-redo");
 assert(dirty&&[trackState(@"t")[@"gain"] floatValue]==0.35f);
 success(@{@"op":@"track-mix",@"track":@"t",@"revision":revision(),@"loop":@YES});
 step(@"project-undo");assert(!engine.voices[0]->playing);
 step(@"project-undo");assert(!dirty&&[saved isEqual:engine.project.document]);
 step(@"project-undo");step(@"project-undo");
 assert([original isEqual:engine.project.document]&&engine.voices[0]->regions.active);
 for(int i=0;i<4;i++)step(@"project-redo");
 assert(engine.voices[0]->playing&&!engine.voices[0]->regions.active);
 for(int i=0;i<33;i++)paint(i%2?@"#123456":@"#abcdef");
 assert([projectState()[@"undoDepth"] intValue]==32);
 for(int i=0;i<32;i++)step(@"project-undo");
 assert([projectState()[@"redoDepth"] intValue]==32&&dirty);
 paint(@"#ABCDEF");
 assert([projectState()[@"redoDepth"] intValue]==0);
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":path,@"discard":@YES}));
 assert(!dirty&&[engine.project.document isEqual:saved]&&!history.undo.count&&!history.redo.count);
 puts("PASS: shared history, busy rollback, stale guards, savepoint, exact replay, attribution, branching, loop safety and eviction");
}

static void checkTempoHistory(){
 auto initial=engine.project.document;
 auto rev=revision();
 auto set=@{@"op":@"tempo",@"bpm":@137,@"client":@"tempo-test",@"revision":rev};
 engine.transport.play();
 success(set);
 assert(engine.transport.bpm()==137&&engine.project.bpm==137&&!engine.transport.running());
 assert(history.undo.count==1&&[history.undo.lastObject.client isEqual:@"tempo-test"]);
 auto changedRevision=revision();
 rejected(set,@"conflict");
 rejected(@{@"op":@"tempo",@"bpm":@301},@"invalid_request");
 success(@{@"op":@"tempo",@"bpm":@137});
 assert([revision() isEqual:changedRevision]&&history.undo.count==1);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([initial isEqual:engine.project.document]&&engine.transport.bpm()==120);
 assert([projectState()[@"redoKind"] isEqual:@"tempo"]);
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert(engine.transport.bpm()==137&&engine.project.bpm==137);
 success(@{@"op":@"project-undo",@"revision":revision()});
 changeTempo(140);
 assert(!history.redo.count&&history.undo.count==1);
 puts("PASS: tempo history, attribution, validation, rewind, no-op and divergence");
}

static void checkRangeSelection(){
 auto rev=revision();
 auto before=engine.project.document;
 auto depth=history.undo.count;
 auto redo=history.redo.count;
 bool edited=dirty;
 auto select=@{@"op":@"range-select",@"tracks":@[@"t"],@"revision":rev,
               @"startTick":@6,@"endTick":@973,@"gridTicks":@240};
 NSDictionary *chosen=success(select)[@"rangeSelection"];
 assert([chosen[@"startTick"] isEqual:@0]&&[chosen[@"endTick"] isEqual:@960]);
 assert([chosen isEqual:projectState()[@"rangeSelection"]]);
 auto preview=@{@"op":@"range-preview",@"revision":rev,@"selectionId":chosen[@"selectionId"]};
 auto first=success(preview);
 assert([first[@"destinationTick"] isEqual:@960]&&[first[@"destinationEndTick"] isEqual:@1920]);
 assert([first[@"copies"][@"t"] count]==1&&[first isEqual:success(preview)]);
 NSMutableDictionary *invalid=[select mutableCopy];
 invalid[@"endTick"]=@7;rejected(invalid,@"invalid_request");
 invalid[@"endTick"]=@NO;rejected(invalid,@"invalid_request");
 invalid[@"tracks"]=NSNull.null;invalid[@"endTick"]=@960;rejected(invalid,@"invalid_request");
 assert([success(@{@"op":@"range-state"})[@"rangeSelection"] isEqual:chosen]);
 NSDictionary *next=success(select)[@"rangeSelection"];
 rejected(preview,@"conflict");
 auto loop=@{@"op":@"range-loop",@"revision":rev,@"selectionId":next[@"selectionId"],@"enabled":@YES};
 assert([success(loop)[@"auditionLoop"][@"endTick"] isEqual:@960]);
 for(int i=0;i<6;i++)engine.transport.advance(4096);
 assert(engine.transport.position()==576);
 rangeGesture(@[@"t"],0,1,0);
 rejected(loop,@"conflict");
 rejected(@{@"op":@"range-loop",@"revision":rev,@"selectionId":rangeSelection[@"selectionId"],@"enabled":@YES},@"invalid_request");
 assert([activeLoop()[@"selectionId"] isEqual:next[@"selectionId"]]);
 success(@{@"op":@"range-loop",@"revision":rev,@"selectionId":next[@"selectionId"],@"enabled":@NO});
 assert(!activeLoop()&&engine.transport.running());
 NSString *token=success(@{@"op":@"range-state"})[@"loopBrace"][@"id"];
 auto patch=@{@"op":@"loop-set",@"revision":rev,@"loopId":token,@"startTick":@480,@"endTick":@1440,@"enabled":@YES};
 auto cursor=engine.transport.position();
 NSDictionary *result=success(patch)[@"loopBrace"];
 assert([result[@"startTick"] isEqual:@480]&&engine.transport.position()==cursor);
 rejected(patch,@"conflict");
 token=result[@"id"];
 rejected(@{@"op":@"loop-set",@"revision":rev,@"loopId":token,@"startTick":@0,@"endTick":@1,@"enabled":@NO},@"invalid_request");
 assert([activeLoop()[@"endTick"] isEqual:@1440]);
 success(@{@"op":@"loop-set",@"revision":rev,@"loopId":token,@"enabled":@NO});
 assert(!activeLoop()&&[loopBrace[@"startTick"] isEqual:@480]&&engine.transport.position()==cursor);
 useBrace(loopBrace,true);
 engine.transport.setTempo(150);
 rebindLoopTempo();
 assert(activeLoop()&&!engine.transport.running());
 requestTransport(RelayKey::Play,PlayFrom::Cursor);
 auto plan=engine.transport.plan(64);
 assert(plan.start==9600&&plan.end==28800);
 engine.transport.setTempo(120);rebindLoopTempo();
 useBrace(loopBrace,false);
 engine.transport.stop();engine.transport.advance(64);
 next=success(select)[@"rangeSelection"];
 success(@{@"op":@"range-clear",@"revision":rev,@"selectionId":next[@"selectionId"]});
 assert(!rangeSelection&&[revision() isEqual:rev]&&[before isEqual:engine.project.document]);
 assert(edited==dirty&&history.undo.count==depth&&history.redo.count==redo);
 puts("PASS: snapped time range, stable preview, stale selection and transient readback");
}
static void checkRegionControl(NSString *dir,NSString *sample){
 NSString *file=[dir stringByAppendingPathComponent:@"arrangement.json"];
 auto r=@{@"id":@"a",@"startFrame":@0,@"lengthFrames":@24000,@"sourceOffsetFrames":@0,
          @"startTick":@0,@"durationTicks":@960};
 auto t=@{@"id":@"t",@"source":sample,@"name":@"Test",@"gain":@0.5,@"pan":@0,@"mute":@NO,@"solo":@NO,@"regions":@[r]};
 auto doc=@{@"loopFrames":@96000,@"loopTicks":@3840,@"sampleRate":@48000,@"bpm":@120,@"ppq":@960,@"tracks":@[t]};
 assert([json(doc) writeToFile:file atomically:YES]);
 auto load=[&]{return @{@"op":@"regions-import",@"path":file,@"revision":revision(),@"discard":@YES};};
 finishOperation(beginOperation(load()));
 assert(!currentPath&&dirty&&[projectState()[@"version"] intValue]==8);
 checkRangeSelection();
 auto initial=engine.project.document;
 auto select=success(@{@"op":@"range-select",@"tracks":@[@"t"],@"revision":revision(),@"startTick":@0,@"endTick":@960});
 NSMutableDictionary *dupRequest=[@{@"op":@"range-preview",@"revision":revision(),@"selectionId":select[@"rangeSelection"][@"selectionId"]} mutableCopy];
 auto preview=success(dupRequest);
 dupRequest[@"op"]=@"range-duplicate";
 auto copied=success(dupRequest);
 assert([copied[@"copies"] isEqual:preview[@"copies"]]&&[copied[@"rangeSelection"][@"startTick"] isEqual:@960]);
 assert([engine.project.tracks[0][@"regions"][1][@"id"] isEqual:preview[@"copies"][@"t"][0]]);
 rejected(dupRequest,@"conflict");
 dupRequest[@"revision"]=revision();rejected(dupRequest,@"conflict");
 dupRequest[@"selectionId"]=rangeSelection[@"selectionId"];dupRequest[@"destinationTick"]=@0;
 rejected(dupRequest,@"audio_collision");
 auto duplicated=engine.project.document;
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([initial isEqual:engine.project.document]);
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert([duplicated isEqual:engine.project.document]);
 finishOperation(beginOperation(load()));
 checkPlacement(dir);
 auto original=engine.project.document;
 assert([success(@{@"op":@"colors"})[@"colors"] count]==60);
 auto colors=[&](NSArray *edits){return @{@"op":@"colors-set",@"revision":revision(),@"edits":edits};};
 auto base=@{@"track":@"t",@"color":@"#112233"};
 auto paint=colors(@[base,@{@"track":@"t",@"region":@"a",@"color":@"#CC8844"},@{@"track":@"t",@"clip":@YES,@"color":@"#AA0033"}]);
 rejected(colors(@[base,@{@"track":@"t",@"color":@"#oops"}]));
 assert([engine.project.document isEqual:original]);
 NSDictionary *tinted=success(paint)[@"tracks"][0];
 assert([tinted[@"effectiveColor"] isEqual:@"#112233"]&&[tinted[@"clipColor"] isEqual:@"#AA0033"]);
 assert([tinted[@"regions"][0][@"color"] isEqual:@"#CC8844"]);
 assert([[RelayProject read:engine.project.document].document isEqual:engine.project.document]);
 rejected(paint,@"conflict");
 rejected(@{@"op":@"regions-undo",@"revision":revision()},@"empty_history");
 success(@{@"op":@"colors-undo",@"revision":revision()});
 assert([engine.project.document isEqual:original]);
 puts("PASS: atomic project colors, conflicts, persistence and undo");
 auto batch=[&](NSArray *edits){return @{@"op":@"regions-edit",@"revision":revision(),@"edits":edits};};
 auto split=batch(@[@{@"action":@"split",@"track":@"t",@"region":@"a",@"atFrame":@11000,@"id":@"b"}]);
 engine.transport.play();
 auto result=success(split);
 assert([result[@"tracks"][0][@"regions"][1][@"sourceOffsetFrames"] intValue]==11000);
 rejected(split,@"conflict");
 NSString *before=revision();
 rejected(batch(@[@{@"action":@"delete",@"track":@"t",@"region":@"a"},
                  @{@"action":@"move",@"track":@"t",@"region":@"b",@"startFrame":@172799999}]));
 assert([revision() isEqual:before]&&[trackState(@"t")[@"regions"] count]==2);
 success(@{@"op":@"regions-undo",@"revision":revision()});
 assert([engine.project.document isEqual:original]&&engine.transport.running());
 auto duplicate=@{@"action":@"duplicate",@"track":@"t",@"region":@"a",@"id":@"copy",@"startFrame":@24000};
 success(batch(@[duplicate]));
 rejected(batch(@[@{@"action":@"move",@"track":@"t",@"region":@"copy",@"startFrame":@12000}]));
 NSMutableDictionary *edit=[batch(@[@{@"action":@"trim",@"track":@"t",@"region":@"copy",@"startFrame":@30000,@"endFrame":@42000},
                    @{@"action":@"move",@"track":@"t",@"region":@"copy",@"startFrame":@49000},
                    @{@"action":@"delete",@"track":@"t",@"region":@"a"}]) mutableCopy];
 edit[@"gridTicks"]=@240;
 NSDictionary *copy=success(edit)[@"tracks"][0][@"regions"][0];
 assert([copy[@"startFrame"] intValue]==48000&&[copy[@"sourceOffsetFrames"] intValue]==6000&&[copy[@"lengthFrames"] intValue]==12000);
 rejected(@{@"op":@"track-mix",@"revision":revision(),@"track":@"t",@"loop":@YES});
 success(batch(@[@{@"action":@"detach",@"track":@"t"}]));
 assert(!engine.voices[0]->regions.active);
 success(batch(@[@{@"action":@"add",@"track":@"t",@"startFrame":@24000,@"lengthFrames":@12000}]));
 assert(engine.voices[0]->regions.active);
 NSMutableDictionary *bad=[doc mutableCopy];bad[@"tracks"]=@[t,t];
 assert([json(bad) writeToFile:file atomically:YES]);
 before=revision();rejected(load());assert([before isEqual:revision()]&&engine.transport.running());
 puts("PASS: atomic region import, rollback, conflict, split, undo, duplicate, move, snap, trim, delete and detach during playback");
}

static void checkWire(NSString *dir){
 root=dir;
 auto exchange=[](NSData *payload){
  assert([payload writeToFile:local(@"request.json") atomically:YES]);
  processRequest(externalCommand);
  assert(![NSFileManager.defaultManager fileExistsAtPath:local(@"request.json")]);
  return (NSDictionary*)[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:local(@"response.json")] options:0 error:nil];
 };
 auto invalid=exchange([@"{" dataUsingEncoding:NSUTF8StringEncoding]);
 checkError(invalid[@"result"]);
 auto reply=exchange(json(@{@"key":@"correlation",@"op":@"project"}));
 assert([reply[@"key"] isEqual:@"correlation"]&&[reply[@"result"][@"revision"] isEqual:revision()]);
 auto stale=exchange(json(@{@"key":@"other",@"op":@"project-new",@"revision":@"outdated"}));
 assert([stale[@"key"] isEqual:@"other"]&&[stale[@"result"][@"code"] isEqual:@"conflict"]);
 puts("PASS: isolated request.json, response correlation, invalid JSON and stale writes");
}

static void checkRangeCommit(NSString *dir,NSString *sample){
 NSString *extra=[dir stringByAppendingPathComponent:@"range.wav"];
 writeSilence(extra);
 auto region=@{@"id":@"r",@"startFrame":@50,@"lengthFrames":@500,@"sourceOffsetFrames":@42,@"source":extra};
 auto sentinel=@{@"tick":@1,@"duration":@1,@"key":@0,@"velocity":@1};
 auto part=@{@"id":@"p",@"name":@"Probe",@"startTick":@0,@"bars":@1,@"enabled":@YES,@"notes":@[sentinel]};
 auto clip=@{@"loop":@NO,@"enabled":@YES,@"bars":@1,@"placements":@[part]};
 auto track=[&](NSString *name)->NSDictionary*{
  NSMutableDictionary *row=[[RelayProject newTrack:sample kind:@"sample"] mutableCopy];
  row[@"id"]=name;row[@"regions"]=@[region];
  // Both storage shapes should publish identical notes. Undo restores
  // the compact pattern byte-for-byte, even after multiple round trips.
  row[@"clip"]=[name isEqual:@"y"]?@{@"loop":@NO,@"enabled":@YES,@"bars":@1,@"notes":@[sentinel]}:clip;
  return [row copy];
 };
 auto fixture=@{@"version":@4,@"selected":@"x",@"bpm":@120,
    @"arrangement":@{@"sampleRate":@48000,@"loopFrames":@192000},
    @"tracks":@[track(@"x"),track(@"y"),track(@"untouched")]};
 NSString *path=[dir stringByAppendingPathComponent:@"range.relayproject"];
 assert([fixture writeToFile:path atomically:YES]);
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"path":path,@"discard":@YES}));
 assert(!dirty&&!history.undo.count&&!history.redo.count);
 auto before=engine.project.document;
 auto plan=ArrangementRange::duplicate(before,@[@"y",@"x"],{0,3840,3840},0,NSUUID.UUID);
 assert(plan.changes.count==2);
 auto current=engine.project;
 auto rev=documentRevision;
 auto &first=*engine.voices[0];
 auto &second=*engine.voices[1];
 auto oldToken=first.revision;
 auto laneVersion=first.laneRevision;
 auto asset=first.regions.spans[0].asset;
 assert(asset&&second.regions.spans[0].asset==asset);
 auto checkPlayer=[](Track &track,bool copied){
  unsigned on=0;
  auto send=[&](unsigned key,unsigned velocity,unsigned offset){
   if(velocity){assert(key==0&&velocity==1&&offset==25);++on;}
  };
  track.player.begin({96000,true,true,120},48000,false,send);
  track.player.until(64,send);
  assert(on==unsigned(copied));
  assert(track.regions.spans.size()==(copied?2:1));
  if(copied)assert(track.regions.spans[1].start==96050&&track.regions.spans[1].source==42);
 };
 auto reject=[&](NSDictionary *patch,NSString *code=nil){
  @try{commitRange(patch);assert(false);}
  @catch(NSException *e){if(code)assert([controlError(e)[@"code"] isEqual:code]);}
  assert(engine.project==current&&[engine.project.document isEqual:before]&&documentRevision==rev);
  assert(first.laneRevision==laneVersion&&first.revision==oldToken);
  assert(!history.undo.count&&!history.redo.count&&!dirty);
 };
 // The second lane fails after the first has already been fully prepared.
 reject(@{@"x":plan.changes[@"x"],@"y":@{@"regions":@[region,region]}});
 reject(@{@"x":plan.changes[@"x"],@"y":@{@"clip":@{@"placements":@[]}}});
 reject(@{@"x":plan.changes[@"x"],@"y":@{@"regions":@[]}});
 reject(@{@"x":plan.changes[@"x"],@"missing":plan.changes[@"y"]});
 reject(@{@"x":@{@"gain":@0}});
 {
  RenderAccess::Claim held(renderAccess);assert(held);
  reject(plan.changes,@"busy");
 }
 checkPlayer(first,false);checkPlayer(second,false);
 NSMutableDictionary *patch=[plan.changes mutableCopy];
 commitRange(patch,{@"range-test"});
 [patch removeAllObjects];
 auto after=engine.project.document;
 assert([current.document isEqual:before]&&engine.project.tracks[2]==current.tracks[2]);
 ++rev;
 assert(documentRevision==rev&&dirty&&history.undo.count==1&&!history.redo.count);
 assert([history.undo.lastObject.kind isEqual:@"range"]&&[history.undo.lastObject.client isEqual:@"range-test"]);
 assert(![first.revision isEqual:oldToken]&&first.laneRevision==laneVersion+1);
 assert(!history.mediaBytes&&first.regions.spans[1].asset==asset&&second.regions.spans[1].asset==asset);
 checkPlayer(first,true);checkPlayer(second,true);checkPlayer(*engine.voices[2],false);
 assert([[RelayProject read:after].document isEqual:after]);
 {
  RenderAccess::Claim held(renderAccess);assert(held);
  rejected(@{@"op":@"project-undo",@"revision":revision()},@"busy");
 }
 assert([engine.project.document isEqual:after]&&history.undo.count==1&&!history.redo.count);
 assert([NSFileManager.defaultManager removeItemAtPath:extra error:nil]);
 // Supersede pending MIDI clips as well as already claimed ones. Replay
 // must use the original IDs and pinned audio even with the file gone.
 for(int i=0;i<6;i++){
  bool redo=i%2;
  replayEdit(redo);
  ++rev;
  assert(documentRevision==rev&&dirty==redo);
  assert([engine.project.document isEqual:redo?after:before]);
  assert(history.undo.count==unsigned(redo)&&history.redo.count==unsigned(!redo));
  assert([((redo?history.undo:history.redo).lastObject.client) isEqual:@"range-test"]);
  if(i<2||i==5){checkPlayer(first,redo);checkPlayer(second,redo);}
 }
 assert(first.regions.spans[1].asset==asset);
 // Exercise clipboard operations after the original external file disappeared.
 auto action=[](NSString *name){
  return [@{@"op":@"arrangement-edit",@"revision":projectRevision(),@"selectionId":selectionToken,@"action":name} mutableCopy];
 };
 rangeGesture(@[@"x",@"y"],0,7680,0);
 auto copied=success(action(@"copy"));
 assert(documentRevision==rev);
 auto cut=success(action(@"cut"));
 assert(!first.regions.sources&&![engine.project.tracks[0][@"regions"] count]&&!engine.project.tracks[1][@"clip"]);
 assert([engine.project.tracks[2] isEqual:current.tracks[2]]&&documentRevision==rev+1);
 NSMutableDictionary *paste=action(@"paste");
 paste[@"clipboardId"]=copied[@"clipboardId"];
 rejected(paste,@"conflict");
 paste[@"clipboardId"]=cut[@"clipboardId"];
 NSMutableDictionary *impossible=[paste mutableCopy];
 [impossible addEntriesFromDictionary:@{@"track":@"untouched",@"tick":@0}];
 auto empty=engine.project.document;
 rejected(impossible,@"invalid_request");
 assert([empty isEqual:engine.project.document]&&documentRevision==rev+1);
 success(paste);
 assert(first.regions.spans[0].asset==asset&&second.regions.spans[0].asset==asset);
 assert(selectedClips.count==8&&history.undo.count==3);
 replayEdit(false);replayEdit(false);
 assert([engine.project.document isEqual:after]);
 selectPoint(pointAt(@"x",10));
 success(action(@"split"));
 NSArray *pieces=engine.project.tracks[0][@"regions"];
 assert(pieces.count==3&&[pieces[1][@"sourceOffsetFrames"] intValue]==242);
 assert([engine.project.tracks[0][@"clip"][@"placements"] count]==3);
 replayEdit(false);assert([engine.project.document isEqual:after]);
 rangeGesture(@[@"x",@"y"],4,10,0);
 success(action(@"delete"));
 assert([engine.project.tracks[0][@"regions"][1][@"startFrame"] intValue]==250);
 replayEdit(false);assert([engine.project.document isEqual:after]);
 selectPoint(pointAt(@"x",7680));
 success(action(@"new-midi"));
 assert([engine.project.tracks[0][@"clip"][@"placements"] count]==3);
 replayEdit(false);assert([engine.project.document isEqual:after]);
 // A body move across two compatible MIDI lanes preserves identity and notes.
 selectClips(@[clipRef(@"x",@"midi",@"p")]);
 NSMutableDictionary *move=action(@"move");
 move[@"track"]=@"y";move[@"tick"]=@7680;
 success(move);
 assert([engine.project.tracks[1][@"clip"][@"placements"][2][@"id"] isEqual:@"p"]);
 replayEdit(false);assert([engine.project.document isEqual:after]);
 rangeGesture(@[@"x"],7670,7680,0);
 success(action(@"duplicate"));
 assert([engine.project.tracks[0][@"clip"][@"placements"][2][@"durationTicks"] intValue]==10);
 replayEdit(false);assert([engine.project.document isEqual:after]);
 auto gate=@{@"tick":@40,@"duration":@90,@"key":@60,@"velocity":@100};
 auto mid=@{@"startTick":@0,@"bars":@1,@"notes":@[gate]};
 auto right=ArrangementEdit::slice(mid,false,80,160,true);
 assert([right[@"notes"][0][@"tick"] intValue]==0&&[right[@"notes"][0][@"duration"] intValue]==50);
 auto repeated=@{@"startFrame":@50,@"lengthFrames":@900,@"repeatFrames":@120,@"phaseFrames":@95};
 assert([ArrangementEdit::slice(repeated,true,105,200,true)[@"phaseFrames"] intValue]==30);
 puts("PASS: guarded clipboard, multi-lane cut + paste, audio source recovery, slice phase, MIDI gates and undo");
 puts("PASS: atomic mixed range, late failure, busy rollback, immutable history, superseded MIDI and shared audio");
}

#include "track-history.mm"
#include "automation-control.mm"
#include "recording-control.mm"

static void checkMidiOnly(){
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 auto cmd=[](NSString *op){return @{@"op":op,@"revision":revision()};};
 success(cmd(@"midi-add"));
 NSString *key=engine.project.selected;
 assert(engine.current()->midiOnly&&[trackState(key)[@"kind"] isEqual:@"midi"]);
 success(cmd(@"project-undo"));assert(!engine.voices.size());
 success(cmd(@"project-redo"));assert(engine.current()->midiOnly);
 success(@{@"op":@"track-arm",@"track":key,@"revision":revision(),@"armed":@YES});
 success(cmd(@"record-start"));
 rejected(cmd(@"midi-add"),@"busy");
 for(unsigned word:{0x20903c64u,0x20803c00u}){
  input.receive(word,0,input.sourceToken(0));
  float l[512],r[512];
  struct {UInt32 count;AudioBuffer ch[2];} out={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
  assert(!engine.mixTracks(nullptr,nullptr,512,(AudioBufferList*)&out));
  for(unsigned j=0;j<512;j++)assert(l[j]==0&&r[j]==0);
 }
 success(cmd(@"record-stop"));
 assert(!engine.current()->port.failures);
 NSArray *notes=trackState(key)[@"clip"][@"placements"][0][@"notes"];
 assert(notes.count==1&&[notes[0][@"key"] intValue]==60);
 NSDictionary *file=[NSPropertyListSerialization propertyListWithData:engine.projectData() options:0 format:nil error:nil];
 assert([file[@"version"] intValue]==10&&[[RelayProject read:file].document isEqual:engine.project.document]);
 success(@{@"op":@"track-remove",@"revision":revision(),@"track":key});
 success(cmd(@"project-undo"));
 assert(engine.current()->midiOnly&&[engine.project.document isEqual:file]);
 puts("PASS: empty MIDI track creation, silent input, recording, project round trip and undo");
}

static void checkMediaResources(NSString *dir){
 auto reset=[](){
  finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
  assert([resources()[@"total"][@"assets"] isEqual:@0]);
 };
 reset();
 NSString *path=[dir stringByAppendingPathComponent:@"converted.wav"];
 writeSilence(path,31);
 success(@{@"op":@"audio-add",@"revision":revision()});
 NSString *track=engine.project.selected;
 auto place=[&](unsigned at,NSString *key){
  finishOperation(beginOperation(@{@"op":@"regions-place",@"track":track,@"revision":revision(),
     @"path":path,@"startFrame":@(at),@"lengthFrames":@48000,@"id":key}));
 };
 auto remove=[&](NSString *key){
  success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[
    @{@"action":@"delete",@"track":track,@"region":key}]});
 };
 place(0,@"one");
 NSDictionary *live=resources()[@"live"];
 assert([live[@"assets"] isEqual:@1]&&[live[@"streamDescriptors"] isEqual:@2]);
 assert([live[@"pcmBytes"] isEqual:@0]&&[live[@"cacheBytes"] unsignedLongLongValue]>0);
 assert([live[@"temporaryBytes"] unsignedLongLongValue]==uint64_t(31*rate)*8);
 auto &wave=*engine.current()->regions.sources[path]->sample.streamWave;
 auto before=wave.detailRevision();
 wave.detail({100,2048},1024);
 for(int i=0;i<1000&&wave.detailRevision()==before;i++)usleep(1000);
 assert(wave.detailRevision()>before&&[resources()[@"live"] isEqual:live]);
 place(48000,@"two");
 assert([resources()[@"total"] isEqual:live]);
 remove(@"one");remove(@"two");
 assert([resources()[@"historyOnly"] isEqual:live]);
 place(0,@"new");
 assert([resources()[@"total"][@"assets"] isEqual:@2]);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([resources()[@"historyOnly"][@"assets"] isEqual:@2]);
 success(@{@"op":@"track-rename",@"track":track,@"name":@"Diverged",@"revision":revision()});
 assert([resources()[@"total"] isEqual:live]);
 reset();
 puts("PASS: converted stream budgets, shared placements, waveform detail, reimport, history divergence and reset");
}

static void checkMediaBudget(){
 ArrangementHistory ledger;
 RegionAsset *a=[RegionAsset new],*b=[RegionAsset new];
 for(RegionAsset *asset in @[a,b]){
  asset->sample.pcm.resize(2048);
  asset->sample.waveform.build(asset->sample.pcm);
 }
 assert(a.storageBytes>2048*sizeof(float));
 ledger.mediaLimit=a.storageBytes;
 auto push=[&](RegionAsset *asset,HistoryEdit edit={}){
  ledger.commit(edit,@"fixture",@{},@"",[](HistoryEdit){},@[asset]);
 };
 push(a);push(a);
 assert(ledger.mediaBytes==a.storageBytes&&ledger.undo.count==2);
 ledger.saved=2;
 push(b);
 assert(ledger.mediaBytes==b.storageBytes&&ledger.undo.count==1&&ledger.saved==0);
 push(a,{nil,@{},false});
 assert(ledger.redo.count==1&&ledger.mediaBytes==a.storageBytes&&!dirty);
 push(b);
 assert(!ledger.redo.count&&ledger.mediaBytes==b.storageBytes);
 ledger.reset();
 assert(!ledger.mediaBytes&&!ledger.retained.count);
 ledger.mediaLimit=1;
 push(a);
 assert(!ledger.undo.count&&!ledger.mediaBytes&&dirty);
 puts("PASS: shared media accounting, eviction, savepoints and oversized actions");
}

// Use Apple's system sampler in-process, without opening a device or host.
static void checkParameterHistory(){
 AudioComponentDescription desc={kAudioUnitType_MusicDevice,kAudioUnitSubType_Sampler,kAudioUnitManufacturer_Apple,0,0};
 auto component=AudioComponentFindNext(nullptr,&desc);
 if(!component){puts("SKIP: Apple Sampler unavailable for AU parameter history");return;}
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 for(int i=0;i<2;++i){
  auto track=std::make_unique<Track>(engine.nextID++);
  auto &au=track->instrument;
  au.plugin=@"AppleSampler";au.desc=desc;
  check(AudioComponentInstanceNew(component,&au.unit),@"Test sampler");au.initUnit();
  engine.appendTrack([RelayProject newTrack:au.plugin kind:@"instrument"],std::move(track));
 }
 [studio refresh];
 NSString *first=engine.project.tracks[0][@"id"],*second=engine.project.tracks[1][@"id"];
 auto &au=engine.voices[0]->instrument;
 auto gain=kAUSamplerParam_Gain;
 auto set=[&](int value){return @{@"op":@"set",@"track":first,@"id":@(gain),@"value":@(value),
                                 @"revision":revision(),@"client":@"au-test"};};
 auto undo=[](){return @{@"op":@"project-undo",@"revision":revision()};};
 auto redo=[](){return @{@"op":@"project-redo",@"revision":revision()};};
 success(@{@"op":@"select",@"track":first});
 history.reset();history.saved=0;
 float original=au.get(gain);
 assert([success(set(-12))[@"value"] floatValue]==-12);
 assert([projectState()[@"undoKind"] isEqual:@"parameter"]&&[projectState()[@"undoClient"] isEqual:@"au-test"]);
 assert([trackState(first)[@"overrides"] count]==1);
 NSString *before=revision();
 success(set(-12));assert([revision() isEqual:before]);
 rejected(set(-200));
 success(@{@"op":@"select",@"track":second});
 rejected(set(-3),@"conflict");
 success(undo());
 assert([engine.project.selected isEqual:second]&&au.get(gain)==original&&!au.edits.count&&!dirty);
 success(redo());
 assert(au.get(gain)==-12&&au.edits.count==1&&engine.voices[1]->instrument.get(gain)==original);
 au.setParam(gain,-8); // native editor moved the control after our write
 rejected(undo(),@"conflict");
 assert(au.get(gain)==-8&&history.undo.count==1&&!history.redo.count);
 au.setParam(gain,-12);
 success(@{@"op":@"select",@"track":first});
 success(@{@"op":@"save",@"slot":@"AUGain"});
 success(@{@"op":@"track-rename",@"track":second,@"revision":revision(),@"name":@"Renamed"});
 success(set(-6));success(undo());assert(au.get(gain)==-12&&au.edits.count==1);
 success(redo());assert(au.get(gain)==-6);
 rejected(@{@"op":@"restore",@"slot":@"Missing"});
 assert(history.undo.count==3);
 success(@{@"op":@"restore",@"slot":@"AUGain"});
 assert(history.undo.count==1&&au.get(gain)==-12);
 success(undo());assert(au.get(gain)==-12&&!history.undo.count);
 success(set(-4));assert(!history.redo.count);
 success(undo());assert(au.get(gain)==-12&&au.edits.count==1);
 puts("PASS: Apple AU parameter history, override membership, focus, native edits and preset boundary");
}

static void checkReturnTrack(){
 finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
 auto add=@{@"op":@"return-add",@"name":@"Room",@"revision":revision()};
 success(add);rejected(add,@"conflict");
 NSString *key=engine.project.selected;
 assert(engine.current()->isReturn&&!input.selected.load()&&showingDevices());
 assert([engine.project.formatVersion isEqual:@5]&&[projectState()[@"latencyFrames"] isEqual:@0]);
 assert([trackState(key)[@"sends"] count]==0);
 auto prior=engine.project.document;
 assert([[RelayProject read:prior].document isEqual:prior]);
 rejected(@{@"op":@"track-mix",@"track":key,@"loop":@YES,@"revision":revision()});
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert(!engine.voices.size());
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert([engine.project.document isEqual:prior]&&engine.current()->isReturn);
 puts("PASS: return creation, silent source, MIDI isolation, recall and replay");
}

// Render a saved route with real audio units in private buffers, using
// the same Rust graph and sample clock that the output callback consumes.
static void checkDelayReturn(NSString *dir,NSString *sample,NSDictionary *delay){
 finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *source=engine.project.selected;
 success(@{@"op":@"return-add",@"name":@"Echo",@"revision":revision()});
 NSString *bus=engine.project.selected;
 success(@{@"op":@"send-set",@"revision":revision(),@"track":source,@"target":bus,@"gain":@0.5});
 NSMutableDictionary *insert=[delay mutableCopy];
 [insert addEntriesFromDictionary:@{@"op":@"device-edit",@"revision":revision(),@"track":bus,@"action":@"add"}];
 finishOperation(beginOperation(insert));
 NSString *key=trackState(bus)[@"inserts"][0][@"id"];
 auto set=[&](unsigned id,float value){
  success(@{@"op":@"device-edit",@"revision":revision(),@"track":bus,@"action":@"set",@"device":key,
            @"id":@(id),@"value":@(value)});
 };
 set(kDelayParam_WetDryMix,100);set(kDelayParam_Feedback,0);set(kDelayParam_DelayTime,.01f);
 NSString *path=[dir stringByAppendingPathComponent:@"return.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":path}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"discard":@YES,@"path":path}));
 assert([trackState(source)[@"sends"][bus] isEqual:@0.5]);
 assert([trackState(bus)[@"inserts"][0][@"id"] isEqual:key]);
 engine.voices[0]->sample.pcm[0]=.5f;
 engine.voices[0]->playing=true;
 engine.transport.play();
 float l[256],r[256],peak=0;
 for(unsigned block=0;block<4;block++){
  RenderBlock context{engine.transport.plan(256,0),nullptr,256,engine.scratch};
  engine.voices.render(context,engine.routes,256,l,r);
  assert(!engine.voices[1]->chain.errors());
  for(unsigned i=0;i<256;i++){
   assert(r[i]==0&&std::isfinite(l[i]));
   if(!block&&!i)assert(l[i]>.2f);
   else if(!block)assert(l[i]==0);
   else peak=std::max(peak,std::abs(l[i]));
  }
 }
 assert(peak>.01f&&peak<=.16f);
 engine.transport.stop();
 auto target=@{@"kind":@"insert",@"device":key,@"parameter":@(kDelayParam_WetDryMix)};
 auto info=success(@{@"op":@"automation-targets",@"track":bus,@"target":target});
 assert([info[@"targets"][0][@"max"] intValue]==100);
 auto lane=[&](double value){
  return @{@"op":@"automation-edit",@"track":bus,@"revision":revision(),@"action":@"replace",@"target":target,
           @"points":@[@{@"tick":@0,@"value":@(value),@"shape":@"linear"}]};
 };
 rejected(lane(101),@"invalid_request");
 success(lane(80));
 rejected(@{@"op":@"device-edit",@"revision":revision(),@"track":bus,@"action":@"set",@"device":key,
            @"id":@(kDelayParam_WetDryMix),@"value":@20},@"invalid_request");
 auto checkLane=[&](){
  RenderBlock context{engine.transport.plan(256,0),nullptr,256,engine.scratch};
  engine.voices.render(context,engine.routes,256,l,r);
  NSDictionary *status=trackState(bus)[@"automationStatus"][0];
  assert([status[@"base"] intValue]==100&&[status[@"value"] intValue]==80&&![status[@"failures"] intValue]);
 };
 checkLane();
 finishOperation(beginOperation(@{@"op":@"project-save",@"revision":revision()}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"discard":@YES,@"path":path}));
 checkLane();
 success(@{@"op":@"automation-edit",@"track":bus,@"revision":revision(),@"action":@"enable",@"target":target,@"enabled":@NO});
 assert(engine.voices[1]->rack.at(key).au.get(kDelayParam_WetDryMix)==100);
 success(@{@"op":@"project-undo",@"revision":revision()});
 success(lane(85));
 rejected(@{@"op":@"device-edit",@"track":bus,@"revision":revision(),@"device":key,@"action":@"remove"},@"invalid_request");
 success(@{@"op":@"project-undo",@"revision":revision()});
 checkLane();
 success(@{@"op":@"automation-edit",@"track":bus,@"revision":revision(),@"action":@"delete",@"target":target});
 assert(![trackState(bus)[@"automation"] count]);
 puts("PASS: AU target discovery, range validation and protection against detached lanes");
 puts("PASS: saved post-fader send through Apple Delay returns a channel-isolated tail across callbacks");
}

static void checkDeviceHistory(NSString *dir,NSString *sample){
 NSDictionary *delay=nil;
 for(NSDictionary *r in success(@{@"op":@"effects"})[@"effects"])
  if([r[@"subtype"] unsignedIntValue]==kAudioUnitSubType_Delay&&
     [r[@"manufacturer"] unsignedIntValue]==kAudioUnitManufacturer_Apple)delay=r;
 if(!delay){puts("SKIP: system delay unavailable");return;}
 finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
 finishOperation(beginOperation(addSample(sample)));
 NSString *track=engine.project.selected;
 auto edit=[&](NSString *action,NSString *device,NSDictionary *options){
  NSMutableDictionary *q=[options mutableCopy];
  q[@"op"]=@"device-edit";q[@"action"]=action;q[@"track"]=track;q[@"revision"]=revision();q[@"device"]=device;
  return [q copy];
 };
 auto undo=[](){return @{@"op":@"project-undo",@"revision":revision()};};
 auto redo=[](){return @{@"op":@"project-redo",@"revision":revision()};};
 auto order=[&]()->NSArray *{return trackState(track)[@"inserts"];};
 for(int i=0;i<2;i++)finishOperation(beginOperation(edit(@"add",nil,delay)));
 assert(order().count==2&&[engine.project.formatVersion isEqual:@5]);
 NSString *first=order()[0][@"id"];
 auto handle=engine.current()->rack.devices[0].get();
 auto beforeLatency=revision();
 handle->invalidateLatency();assert(handle->latencyChanged());
 refreshLatencyPlans();
 assert(!handle->latencyChanged()&&[revision() isEqual:beforeLatency]);
 NSDictionary *move=edit(@"move",first,@{@"index":@1});
 success(move);rejected(move,@"conflict");
 assert(engine.current()->rack.devices[1].get()==handle);
 deviceAction(@"bypass",track,first,@{@"bypass":@YES});
 assert([order()[1][@"bypass"] boolValue]);
 success(undo());assert(![order()[1][@"bypass"] boolValue]);
 success(redo());
 auto wet=@(kDelayParam_WetDryMix);
 auto read=@{@"op":@"device",@"track":track,@"device":first,@"id":wet};
 float initial=[success(read)[@"value"] floatValue];
 success(edit(@"set",first,@{@"id":wet,@"value":@17}));
 assert([success(read)[@"value"] floatValue]==17);
 success(edit(@"remove",first,@{}));
 assert(order().count==1);
 finishOperation(beginOperation(undo()));
 assert(order().count==2&&[success(read)[@"value"] floatValue]==17);
 success(undo());assert([success(read)[@"value"] floatValue]==initial);
 success(redo());
 success(@{@"op":@"track-remove",@"revision":revision(),@"track":track});
 finishOperation(beginOperation(undo()));
 assert([success(read)[@"value"] floatValue]==17);
 NSString *path=[dir stringByAppendingPathComponent:@"fx.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"revision":revision(),@"path":path}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"revision":revision(),@"discard":@YES,@"path":path}));
 assert([order()[1][@"id"] isEqual:first]&&[order()[1][@"bypass"] boolValue]);
 assert([success(read)[@"value"] floatValue]==17);
 checkDelayReturn(dir,sample,delay);
 puts("PASS: identical AU inserts, reorder, UI bypass, parameter undo, track restore and project recall");
}

// Opt-in third-party integration. Use the same worker and control boundary
// as the app with a fresh instance. Never open an audio device or editor.
static void checkInstrumentLifecycle(NSString *source){
 if(!source.length)return;
 finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
 finishOperation(beginOperation(@{@"op":@"track-add",@"kind":@"instrument",@"source":source,@"revision":revision()}));
 NSString *key=engine.project.selected;
 auto endpoint=engine.current()->port.id;
 auto &instrument=engine.current()->instrument;
 NSDictionary *parameter=nil;
 for(NSDictionary *p in instrument.params){
  if([p[@"write"] boolValue]&&[p[@"min"] floatValue]<[p[@"max"] floatValue]){parameter=p;break;}
 }
 assert(parameter);
 NSNumber *number=parameter[@"id"];
 UInt32 identifier=number.unsignedIntValue;
 float before=instrument.get(identifier);
 float low=[parameter[@"min"] floatValue],high=[parameter[@"max"] floatValue];
 float target=before==low?high:low;
 auto response=success(@{@"op":@"set",@"track":key,@"id":number,@"value":@(target),@"revision":revision()});
 float after=[response[@"value"] floatValue];
 assert(after!=before);
 success(@{@"op":@"track-remove",@"revision":revision(),@"track":key});
 assert(!engine.current());
 auto undo=[](){return @{@"op":@"project-undo",@"revision":revision()};};
 auto redo=[](){return @{@"op":@"project-redo",@"revision":revision()};};
 finishOperation(beginOperation(undo()));
 assert([engine.project.selected isEqual:key]&&engine.current()->port.id!=endpoint);
 auto &restored=engine.current()->instrument;
 assert(restored.get(identifier)==after&&restored.edits[number.stringValue]);
 success(undo());
 assert(restored.get(identifier)==before&&!restored.edits[number.stringValue]);
 success(redo());
 assert(restored.get(identifier)==after);
 success(redo());
 assert(!engine.current());
 puts("PASS: AU removal, asynchronous restoration, parameter replay across a new instance and redo");
}

static void checkSendControl(NSString *dir,NSString *sample){
 finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 auto schema=success(@{@"op":@"commands"});
 assert([schema[@"requiresRevision"] containsObject:@"send-set"]);
 assert([schema[@"fields"][@"send-set"] containsObject:@"target"]);
 finishOperation(beginOperation(addSample(sample)));
 NSString *source=engine.project.selected;
 auto sendsMenu=[&](){return [trackMenu(source) itemWithTitle:@"Sends"].submenu;};
 assert([sendsMenu() itemWithTitle:@"New Return Track…"]);
 auto add=[](NSString *name){
  success(@{@"op":@"return-add",@"revision":revision(),@"name":name});
  return engine.project.tracks.lastObject[@"id"];
 };
 NSString *room=add(@"Room"),*echo=add(@"Echo");
 auto send=[](NSString *from,NSString *to,id gain){
  return @{@"op":@"send-set",@"revision":revision(),@"track":from,@"target":to,@"gain":gain,@"client":@"mixer"};
 };
 auto undo=[](){success(@{@"op":@"project-undo",@"revision":revision()});};
 auto redo=[](){success(@{@"op":@"project-redo",@"revision":revision()});};
 auto original=engine.project.document;
 for(id invalid in @[@NO,@-1,@1.1,NSNull.null,@"0.5"])
  rejected(send(source,room,invalid),@"invalid_request");
 rejected(send(source,@"missing",@1),@"not_found");
 rejected(send(room,source,@1),@"invalid_request");
 rejected(send(room,room,@1),@"invalid_request");
 auto menu=sendsMenu();
 auto half=[[menu itemAtIndex:0].submenu itemWithTitle:@"50%"];
 assert(half&&[half.representedObject[@"target"] isEqual:room]);
 auto stale=send(source,echo,@1);
 assert([NSApp sendAction:half.action to:half.target from:half]);
 assert([trackState(source)[@"sends"][room] isEqual:@.5]);
 rejected(stale,@"conflict");
 auto edited=engine.project.document;
 undo();assert([engine.project.document isEqual:original]);
 redo();assert([engine.project.document isEqual:edited]);
 auto rev=revision();
 success(send(source,room,@.5));
 assert([rev isEqual:revision()]);
 auto result=success(send(source,echo,@.375));
 assert([result[@"undoKind"] isEqual:@"send"]&&[result[@"undoClient"] isEqual:@"mixer"]);
 assert([result[@"tracks"][0][@"sends"] count]==2);
 success(send(room,echo,@1));
 // Menus retain both identities and the revision at opening. A stale
 // level command cannot overwrite a newer edit from the control channel.
 success(send(source,room,@.75));
 rejected(half.representedObject,@"conflict");
 assert([trackState(source)[@"sends"][room] isEqual:@.75]);
 auto routed=engine.project.document;
 auto depth=history.undo.count;
 rejected(send(echo,room,@.25),@"invalid_request");
 rejected(@{@"op":@"track-remove",@"track":room,@"revision":revision()});
 {
  RenderAccess::Claim claim(renderAccess);assert(claim);
  rejected(send(source,room,@0),@"busy");
  rejected(@{@"op":@"project-undo",@"revision":revision()},@"busy");
 }
 assert([routed isEqual:engine.project.document]&&history.undo.count==depth);
 // Probe the compiled route with a single left impulse in the silent fixture.
 // Dry + room + direct echo + echo fed by the room, both returns at unity.
 auto checkMix=[&](float roomGain){
  auto &voice=*engine.voices[trackIndex(@{@"track":source})];
  assert(!voice.playing&&voice.sample.pcm[0]==0);
  voice.sample.pcm[0]=.125f;voice.playing=true;
  RenderBlock block{{{0,true,false,120}},nullptr,1,engine.scratch};
  float l,r;
  engine.voices.render(block,engine.routes,1,&l,&r);
  voice.sample.pcm[0]=0;voice.playing=false;
  assert(std::abs(l-.125f*voice.mix.gain.load()*(1+roomGain+.375f+roomGain))<1e-6f&&r==0);
 };
 checkMix(.75f);
 success(@{@"op":@"track-move",@"track":echo,@"index":@0,@"revision":revision()});
 checkMix(.75f);undo();
 success(send(source,room,@0));
 checkMix(0);
 assert(!trackState(source)[@"sends"][room]&&[trackState(source)[@"sends"][echo] isEqual:@.375]);
 undo();assert([routed isEqual:engine.project.document]);checkMix(.75f);
 NSString *path=[dir stringByAppendingPathComponent:@"Sends.relayproject"];
 finishOperation(beginOperation(@{@"op":@"project-save-as",@"path":path,@"revision":revision()}));
 finishOperation(beginOperation(@{@"op":@"project-open",@"path":path,@"revision":revision()}));
 assert([routed isEqual:engine.project.document]);checkMix(.75f);
 // Exercise the native event loop, including multiple updates in one drag.
 auto findSend=[](unsigned index,NSString *target)->RelayFader*{
  auto strip=scroll.rows[index];[strip prepareControls];
  for(NSView *v in strip.subviews)
   if([v isKindOfClass:RelayFader.class]&&[((RelayFader*)v).sendTarget isEqual:target])return (RelayFader*)v;
  return nil;
 };
 auto knob=findSend(0,room);
 assert(knob&&knob.doubleValue==75&&!findSend(1,room));
 auto mouse=[&](NSEventType type,int dx,int clicks){
  NSPoint point=[knob convertPoint:NSMakePoint(10+dx,10) toView:nil];
  return [NSEvent mouseEventWithType:type location:point modifierFlags:0 timestamp:0
          windowNumber:mainWindow.windowNumber context:nil eventNumber:1 clickCount:clicks pressure:1];
 };
 auto plan=engine.routes.get();
 auto previous=history.undo.count;
 [NSApp postEvent:mouse(NSEventTypeLeftMouseUp,-50,1) atStart:YES];
 [NSApp postEvent:mouse(NSEventTypeLeftMouseDragged,-50,1) atStart:YES];
 [NSApp postEvent:mouse(NSEventTypeLeftMouseDragged,-20,1) atStart:YES];
 [knob mouseDown:mouse(NSEventTypeLeftMouseDown,0,1)];
 assert(engine.routes.get()==plan&&history.undo.count==previous+1);
 assert(knob.doubleValue==50&&[knob.readout isEqual:@"50%"]);checkMix(.5f);
 undo();assert(knob.doubleValue==75);checkMix(.75f);
 redo();checkMix(.5f);
 [knob mouseDown:mouse(NSEventTypeLeftMouseDown,0,2)];
 assert(!trackState(source)[@"sends"][room]);checkMix(0);
 undo();undo();checkMix(.75f);
 NSString *third=add(@"Hall");
 assert(!nextSends.hidden&&!findSend(0,third));
 [studio pageSends:nil];
 assert(findSend(0,third)&&!findSend(0,room));
 success(@{@"op":@"track-rename",@"track":third,@"name":@"Hall FX",@"revision":revision()});
 assert([findSend(0,third).toolTip isEqual:@"Send to Hall FX"]);
 undo();undo();
 assert(nextSends.hidden&&findSend(0,room)&&[routed isEqual:engine.project.document]);
 puts("PASS: compact send drag, in-place level update, double-click reset, history and return paging");
 puts("PASS: post-fader sends, track menu, conflict, attribution, cycle and busy rollback, undo and reopen");
}
// A deterministic AU property handler exercises compensation without a
// plug-in registry. The device has no dry signal while a replan is pending.
#include "warp-control.mm"
static void checkInstrumentLatency(){
 finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
 struct Fixture:AudioComponentPlugInInterface {double frames=13;};
 Fixture api{};
 api.Lookup=[](SInt16 selector)->AudioComponentMethod{
  if(selector!=kAudioUnitGetPropertySelect)return nullptr;
  auto timing=+[](void *context,AudioUnitPropertyID property,AudioUnitScope,AudioUnitElement,void *out,UInt32*)->OSStatus{
   assert(property==kAudioUnitProperty_Latency);
   *static_cast<Float64*>(out)=static_cast<Fixture*>(context)->frames/48000.;
   return noErr;
  };
  return reinterpret_cast<AudioComponentMethod>(timing);
 };
 auto track=std::make_unique<Track>(engine.nextID++);
 auto &source=track->instrument;
 source.direct=&api;
 source.observeLatency(48000);
 engine.appendTrack([RelayProject newTrack:@"Timing" kind:@"instrument"],std::move(track));
 auto rev=revision();
 assert(engine.routes.latency()==13&&routeNode(*engine.current()).latency==13);
 assert(prepareRoutes(engine.project,engine.voices,0,19).latency()==32);
 @try{(void)prepareRoutes(engine.project,engine.voices,0,UINT_MAX);assert(false);}
 @catch(NSException *){}
 source.invalidateLatency();
 api.frames=17;
 assert(source.refreshLatency()==17&&source.latency()==13);
 api.frames=23;
 source.invalidateLatency(); // arrives before the older preparation commits
 source.acknowledgeLatency();
 assert(source.latencyChanged());
 refreshLatencyPlans();
 assert(engine.routes.latency()==23&&!source.latencyChanged());
 api.frames=96001;
 source.invalidateLatency();
 refreshLatencyPlans();
 assert(engine.routes.latency()==23&&source.latency()==23&&source.latencyChanged());
 api.frames=0;
 refreshLatencyPlans();
 assert(!source.latencyChanged()&&!engine.routes.get()&&[revision() isEqual:rev]);
 assert([trackState(engine.project.selected)[@"sourceLatencyFrames"] isEqual:@0]);
 engine.removeTrack(0);
 puts("PASS: instrument and insert latency, overflow, notification race, failed replan and fast-path recovery");
}

int main(){@autoreleasepool{
 [NSApplication sharedApplication];
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 [studio buildWindow];
 NSFileManager *files=NSFileManager.defaultManager;
 NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 assert([files createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]);
 @try{
  NSString *sample=[dir stringByAppendingPathComponent:@"silent fixture.wav"];
  writeSilence(sample);
  assert([success(@{@"op":@"status"})[@"backend"] isEqual:@"rust"]);
  puts("PASS: Rust desktop backend");
  checkWire(dir);
  checkExternalControl();
  checkClient(dir);
  checkRestartFailure(dir,sample);
  finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision()}));
  assert(success(@{@"op":@"commands"})[@"commands"]);
  assert([projectState()[@"bpm"] intValue]==120);
  checkProjectLease(dir);
  checkTempoHistory();
  finishOperation(beginOperation(@{@"op":@"project-new",@"discard":@YES,@"revision":revision()}));
  checkConflicts(dir,sample);
  checkProject(dir,sample);
  checkRegionControl(dir,sample);
  checkHistory(dir);
  checkRangeCommit(dir,sample);
  checkTrackHistory(dir);
  checkMissingInstrument();
  checkMediaBudget();checkMediaResources(dir);
  checkAutomation(dir,sample);
  checkAudioDrop(sample);checkMidiOnly();checkArm(sample);checkRecording(dir,sample);checkTakeSegments();checkAudioRecording(dir,sample);checkWarp(dir,sample);
  checkSendControl(dir,sample);
  checkParameterHistory();
  checkInstrumentLatency();
  checkReturnTrack();
  checkDeviceHistory(dir,sample);
  checkInstrumentLifecycle(NSProcessInfo.processInfo.environment[@"RELAY_TEST_AU"]);
 }@finally{
  engine.shutdown();
  assert([files removeItemAtPath:dir error:nil]);
 }
}}
