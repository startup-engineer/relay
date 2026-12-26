// The AppKit main thread owns the revision, current document and operation log.
// Revisions are scoped to one process so an old client cannot edit a new session.
static NSString *projectRevision(){
 static NSString *session=NSUUID.UUID.UUIDString;
 return [session stringByAppendingFormat:@"-%llu",(unsigned long long)documentRevision];
}
static void checkRevision(uint64_t revision){
 expect(revision==documentRevision,@"conflict",@"The project changed during the operation. Read project again.");
}
static NSDictionary *controlError(NSException *e){
 return @{@"error":e.reason?:@"Request failed",@"code":e.userInfo[@"code"]?:@"invalid_request"};
}
static void checkFields(NSDictionary *q,NSArray<NSString*> *extra){
 for(NSString *field in q)
  require([@[@"op",@"key",@"revision",@"track"] containsObject:field]||[extra containsObject:field],
          [@"Unexpected field: " stringByAppendingString:field]);
}
// Retry only on the control thread. The callback never waits. A successful
// claim must publish the entire prepared batch without validation or cleanup.
template<class Publish> static void publishArrangement(Publish publish){
 double deadline=CACurrentMediaTime()+.01;
 for(;;){
  RenderAccess::Claim claim(renderAccess);
  if(claim){publish();return;}
  expect(CACurrentMediaTime()<deadline,@"busy",@"Audio busy. Retry the edit.");
  usleep(50);
 }
}
#include "TrackControl.mm"

static NSString *textField(NSDictionary *q,NSString *field){
 NSString *s=q[field];
 require([s isKindOfClass:NSString.class]&&s.length&&[s rangeOfString:@"\0"].location==NSNotFound,
         [@"Invalid or missing " stringByAppendingString:field]);
 return s;
}
static unsigned trackIndex(NSDictionary *q){
 NSString *key=textField(q,@"track");
 NSUInteger i=[[engine.project.tracks valueForKey:@"id"] indexOfObject:key];
 expect(i!=NSNotFound,@"not_found",@"Unknown track");
 return unsigned(i);
}
#include "ParameterControl.mm"
#include "ColorControl.mm"
#include "MidiControl.mm"
#include "RegionControl.mm"
#include "WarpControl.mm"
#include "AudioPlacement.mm"
#include "RangeCommit.mm"
#include "SendControl.mm"

static NSArray *automationStatus(unsigned i,NSArray *lanes){
 NSMutableArray *out=[NSMutableArray array];
 for(NSDictionary *lane in lanes){
  NSDictionary *target=lane[@"target"];
  NSMutableDictionary *state=[@{@"target":target,@"mode":@"disabled"} mutableCopy];
  if([lane[@"enabled"] boolValue]){
   if(target[@"parameter"])[state addEntriesFromDictionary:engine.voices[i]->auAutomation.status(target)];
   else{
    state[@"mode"]=@"sample";
    state[@"value"]=engine.routes.automationValue(i,target);
   }
  }
  [out addObject:state];
 }
 return out;
}
static NSDictionary *readTrack(unsigned i,bool includeParameters){
 auto &v=*engine.voices[i];
 NSDictionary *row=engine.project.tracks[i];
 NSMutableDictionary *r=[[row dictionaryWithValuesForKeys:@[@"id",@"name",@"kind",@"source",@"gain",@"pan",@"mute",@"solo"]] mutableCopy];
 [r addEntriesFromDictionary:@{@"index":@(i),@"armed":@(trackArmed(i)),@"revision":projectRevision(),
   @"color":row[@"color"]?:NSNull.null,@"clipColor":row[@"clipColor"]?:NSNull.null,
   @"effectiveColor":TrackColors::hex(TrackColors::base(row)),
   @"clip":row[@"clip"]?:emptyClip(),@"clipRevision":v.revision,@"clipTriggers":@(v.player.triggers.load()),
   @"sourceLatencyFrames":@(v.instrument.latency()),@"sourceLatencyChanged":@(v.instrument.latencyChanged()),
   @"automationStatus":automationStatus(i,row[@"automation"]),
   @"automation":row[@"automation"]?:@[],
   @"sends":row[@"sends"]?:@{},@"inserts":v.rack.describe(row[@"inserts"]),@"peak":@(v.mix.peak.load()),@"midiOn":@(v.port.on.load()),@"midiOff":@(v.port.off.load()),
   @"midiErrors":@(v.port.failures.load()),@"renderError":@(v.error.load())}];
 if(v.sampler){
  r[@"audioLane"]=@(v.audioLane);
  r[@"input"]=feedName(v.route.feed);
  r[@"monitor"]=@[@"auto",@"in",@"off"][unsigned(v.route.monitor)];
  NSMutableArray *cuts=[NSMutableArray array],*mapping=[NSMutableArray array];
  for(unsigned j=0;j<=v.slices.count;++j){
   [cuts addObject:@(v.slices.edge[j])];
   if(j<v.slices.count)[mapping addObject:@{@"slice":@(j),@"key":@(v.slices.root+j)}];
  }
  r[@"regions"]=row[@"regions"]?:NSNull.null;
  if(v.regions.sources){
   NSMutableDictionary *lengths=[NSMutableDictionary dictionary];
   NSMutableDictionary *streams=[NSMutableDictionary dictionary];
   for(NSString *path in v.regions.sources){
    RegionAsset *asset=v.regions.sources[path];
    lengths[path]=@(asset->sample.frames());
    if(auto *reader=asset->reader.get())
     streams[path]=@{@"direct":@(asset->direct),@"cacheBytes":@(reader->storageBytes()),
                     @"waveformBytes":@(asset->sample.streamWave->storageBytes()),
                     @"misses":@(reader->misses()),@"failed":@(reader->failed())};
   }
   r[@"streams"]=streams;
   r[@"regionSourceFrames"]=lengths;
  }
  r[@"arrangement"]=engine.project.arrangement?:NSNull.null;
  if(v.audioLane)return r;
  auto &s=*v.sampler;
  [r addEntriesFromDictionary:@{@"loop":@(v.playing.load()),@"cuts":cuts,@"rootKey":@(v.slices.root),
   @"mapping":mapping,@"frames":@(v.length()),@"choke":@(s.choke.load()),@"activeMask":@(s.activeMask.load()),
   @"voices":@(s.activeVoices.load()),@"triggers":@(s.triggerCount.load()),@"lastKey":@(s.lastKey.load()),
   @"lastSlice":@(s.lastSlice.load()),@"cursor":@(s.cursor.load())}];
 }else if(v.instrument.unit){
  auto &au=v.instrument;
  r[@"parameterCount"]=@(au.params.count);
  NSMutableDictionary *overrides=[NSMutableDictionary dictionary];
  for(NSString *key in au.edits){
   @try{float x=au.get(key.intValue);if(std::isfinite(x))overrides[key]=@(x);}
   @catch(NSException *e){overrides[key]=NSNull.null;}
  }
  r[@"overrides"]=overrides;
  r[@"editorOpen"]=@(v.window.visible);
  if(includeParameters){
   auto timing=uiStats.measure(DesktopStats::ReadParameters);
   NSMutableArray *values=[NSMutableArray array];
   for(NSDictionary *p in au.params){
    NSMutableDictionary *entry=[p mutableCopy];
    @try{
     float x=au.get([p[@"id"] unsignedIntValue]);
     if(std::isfinite(x))entry[@"value"]=@(x);
    }@catch(NSException *e){entry[@"error"]=e.reason?:@"Unreadable";}
    [values addObject:entry];
   }
   r[@"parameters"]=values;
  }
 }
 return r;
}
static BeatClock renderClock(){return {rate,double(engine.project.bpm)};}
static Offline::Range renderRange(NSDictionary *q){
 auto clock=renderClock();
 if(!q[@"startTick"]&&!q[@"endTick"])return {clock,0,songEnd()};
 require(integerIn(q[@"startTick"],0,UINT32_MAX)&&integerIn(q[@"endTick"],1,UINT32_MAX),
         @"Supply both startTick and endTick, or omit both to render the song");
 unsigned first=[q[@"startTick"] unsignedIntValue],last=[q[@"endTick"] unsignedIntValue];
 return {clock,first,{clock.frame(last),last}};
}
static NSDictionary *readProject(){
 NSMutableArray *rows=[NSMutableArray array];
 for(unsigned i=0;i<engine.voices.size();i++)[rows addObject:readTrack(i,false)];
 NSDictionary *status=legacyCommand(@{@"op":@"status"});
 auto end=songEnd();
 return @{@"renderCheck":Offline::Range(renderClock(),0,end).describe(projectRevision()),
          @"songEnd":@{@"frame":@(end.frame),@"tick":@(end.tick),@"seconds":@(end.frame/rate)},
          @"audioInput":inputState(),@"recording":status[@"recording"],@"audio":status[@"audio"],@"audioRestartError":status[@"audioRestartError"],
          @"transport":[status dictionaryWithValuesForKeys:@[@"transportMode",@"transportFrame",@"bar",@"beat",@"tick",@"running"]],
          @"revision":projectRevision(),@"path":currentPath?:@"",@"selected":engine.project.selected,
          @"tracks":rows,@"dirty":@(dirty),@"needsSave":@(needsSavePrompt()),@"bpm":@(engine.project.bpm),
          @"latencyFrames":@(engine.routes.latency()),@"ppq":@(BeatClock::ppq),@"rate":@(rate),@"version":engine.project.formatVersion,
          @"arrangement":engine.project.arrangement?:NSNull.null,@"regionSelection":regionSelection?:NSNull.null,
          @"loopBrace":loopBrace,@"auditionLoop":activeLoop()?:NSNull.null,@"rangeSelection":rangeSelection?:NSNull.null,@"historyMediaBytes":@(history.mediaBytes),@"historyMediaLimit":@(history.mediaLimit),
          @"regionUndoDepth":@(history.undo.count),@"undoDepth":@(history.undo.count),@"redoDepth":@(history.redo.count),
          @"undoKind":history.undo.lastObject.kind?:NSNull.null,@"redoKind":history.redo.lastObject.kind?:NSNull.null,
          @"undoClient":history.undo.lastObject.client?:NSNull.null,@"redoClient":history.redo.lastObject.client?:NSNull.null};
}

// Keep compact receipts, never snapshots of samples, projects or plug-in state.
static NSMutableArray<NSDictionary*> *operations;

static bool fileOperationPending(){
 return [operations.lastObject[@"status"] isEqual:@"pending"];
}

static NSDictionary *scheduleOperation(NSString *op,NSString *client,void (^start)(MediaCompletion),NSDictionary *(^result)()=nil){
 if(!operations)operations=[NSMutableArray array];
 if(operations.count>=64)[operations removeObjectAtIndex:0];
 NSString *token=NSUUID.UUID.UUIDString;
 NSMutableDictionary *pending=[@{@"operation":token,@"command":op,@"status":@"pending"} mutableCopy];
 if(client)pending[@"client"]=client;
 NSDictionary *receipt=[pending copy];
 [operations addObject:receipt];
 const auto revision=documentRevision;
 MediaCompletion finish=^(NSException *error){
  NSMutableDictionary *r=[receipt mutableCopy];
  r[@"status"]=error?@"failed":@"succeeded";
  r[@"revision"]=projectRevision();
  if(engine.audio.restartError)r[@"audioRestartError"]=@(engine.audio.restartError);
  if(error)[r addEntriesFromDictionary:controlError(error)];
  else{
   r[@"selected"]=engine.project.selected;
   r[@"path"]=currentPath?:@"";
   if(result)r[@"result"]=result();
  }
  operations[operations.count-1]=[r copy];
 };
 dispatch_async(dispatch_get_main_queue(),^{
  @try{checkRevision(revision);start(finish);}
  @catch(NSException *e){
   if([op isEqual:@"record-start"]||[op isEqual:@"record-stop"]||[op isEqual:@"audio-input"])showIssue(e.reason);
   finish(e);
  }
 });
 return receipt;
}

// Restoring a plug-in uses the same worker and operation receipt as adding
// one. Synchronous edits still return the complete project immediately.
static NSDictionary *replayEdit(bool redo,NSString *kind,NSString *client){
 expect(!fileOperationPending(),@"busy",@"Wait for the active file operation");
 HistoryAction *action=(redo?history.redo:history.undo).lastObject;
 expect(action&&(!kind||[action.kind isEqual:kind]),@"empty_history",@"No matching edit at the history cursor");
 HistoryEdit edit{action.client,action.patch,redo};
 if(auto apply=std::get_if<HistoryApply>(&action->replay)){
  (*apply)(edit);
  return nil;
 }
 expect(canStartImport(),@"busy",@"Wait for media loading");
 auto load=std::get<HistoryLoad>(action->replay);
 return scheduleOperation(redo?@"project-redo":@"project-undo",client,^(MediaCompletion done){
  load(edit,^(NSException *error){
   if(error)showIssue(error.reason);
   done(error);
  });
 });
}

static void saveFromAgent(NSString *path,bool create,MediaCompletion finish){
 NSData *data=engine.projectData(),*previous=savedBytes;
 const auto revision=documentRevision;
 const auto active=currentFile;
 auto save=std::make_shared<ProjectSave>();
 agentSaving=true;updateDeviceControls();
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  NSException *error=nil;
  @try{save->stage(path,data,active,previous,create);}
  @catch(NSException *e){error=e;}
  dispatch_async(dispatch_get_main_queue(),^{
   agentSaving=false;updateDeviceControls();
   @try{
    if(error)@throw error;
    checkRevision(revision);
    finishSave(path,data,save->publish());
    finish(nil);
   }@catch(NSException *e){finish(e);}
  });
 });
}

// Only the operation log is accessed from the main thread during a bounce.
// The worker owns the graph until completion, including plug-in state capture.
static NSDictionary *renderCommand(NSDictionary *q,NSString *client){
 checkFields(q,@[@"path",@"startTick",@"endTick"]);
 NSString *path=textField(q,@"path");
 auto range=renderRange(q);
 if(auto code=range.failure()){
  NSString *reason=!range.end?@"The arrangement has no content to render":
    range.end<=range.begin?@"Render end must follow start":
    [NSString stringWithFormat:@"Render exceeds %@. Maximum end tick is %llu",code,
      (unsigned long long)range.maxEndTick()];
  expect(false,code,reason);
 }
 __block NSDictionary *result=nil;
 return scheduleOperation(@"render",client,^(MediaCompletion done){
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
   @autoreleasepool{
    NSException *error=nil;
    @try{result=offlineRender(path,range);}
    @catch(NSException *e){error=e;}
    dispatch_async(dispatch_get_main_queue(),^{done(error);});
   }
  });
 },^NSDictionary *{return result;});
}

static NSDictionary *fileCommand(NSDictionary *q,NSString *client){
 NSString *op=q[@"op"];
 expect(canStartImport()&&!mainWindow.attachedSheet,@"busy",@"File selection or loading is in progress");
 if([op isEqual:@"render"])return renderCommand(q,client);
 if([op isEqual:@"region-warp"]){
  checkFields(q,@[@"region",@"enabled",@"bars",@"bpm",@"markers",@"mode"]);
  return scheduleOperation(op,client,^(MediaCompletion done){warpRegion(q,done,client);});
 }
 if([op isEqual:@"regions-place"]||[op isEqual:@"regions-place-new"]){
  checkFields(q,@[@"path",@"startFrame",@"sourceOffsetFrames",@"lengthFrames",@"id",@"name"]);
  return scheduleOperation(op,client,^(MediaCompletion done){placeRegion(q,done,client);});
 }
 if([op isEqual:@"track-add"]){
  checkFields(q,@[@"source",@"kind"]);
  NSString *kind=textField(q,@"kind"),*source=textField(q,@"source");
  bool sample=[kind isEqual:@"sample"];
  require(sample?source.isAbsolutePath:[kind isEqual:@"instrument"],@"Use sample with an absolute path or instrument with a component basename");
  require(engine.voices.size()<32,@"Maximum 32 tracks");
  return scheduleOperation(op,client,^(MediaCompletion done){
   if(sample)[studio importSample:source client:client completion:done];
   else [studio importInstrument:source client:client completion:done];
  });
 }
 bool importing=[op isEqual:@"regions-import"];
 bool opening=importing||[op isEqual:@"project-open"],creating=[op isEqual:@"project-new"];
 bool saveAs=[op isEqual:@"project-save-as"];
 if(opening||creating){
  checkFields(q,opening?@[@"path",@"discard"]:@[@"discard"]);
  require(!q[@"discard"]||clipFlag(q[@"discard"]),@"discard must be boolean");
  expect(!needsSavePrompt()||[q[@"discard"] boolValue],@"unsaved",@"Save the current project before replacing it or explicitly discard changes.");
 }else checkFields(q,saveAs?@[@"path"]:@[]);
 NSString *path=creating?nil:(opening||saveAs?textField(q,@"path"):currentPath);
 if(importing)require(path.isAbsolutePath&&[path.pathExtension.lowercaseString isEqual:@"json"],@"Provide an absolute .json path");
 else if(!creating)require(path.isAbsolutePath&&[path.pathExtension.lowercaseString isEqual:@"relayproject"],@"Provide an absolute .relayproject path. Untitled projects need Save As.");
 return scheduleOperation(op,client,^(MediaCompletion done){
  if(opening||creating)[studio importProject:path completion:done];
  else saveFromAgent(path,saveAs,done);
 });
}

#include "Presentation.mm"
#include "RangeControl.mm"

static NSDictionary *operationReceipt(NSString *token){
 if(auto receipt=motionReceipt(token))return receipt;
 for(NSDictionary *r in operations)if([r[@"operation"] isEqual:token])return r;
 return nil;
}

#include "ExternalControl.mm"

#include "DeviceControl.mm"
#include "AutomationControl.mm"
#include "RecordingControl.mm"
static void armTrack(NSDictionary *q){
 expect(!recording,@"busy",@"Finish or discard the take before changing arm");
 checkFields(q,@[@"armed",@"additive"]);
 unsigned index=trackIndex(q);
 require(!engine.voices[index]->isReturn,@"Return tracks cannot record MIDI");
 require(clipFlag(q[@"armed"])&&(!q[@"additive"]||clipFlag(q[@"additive"])),@"Expected boolean arm flags");
 bool on=[q[@"armed"] boolValue],exclusive=on&&![q[@"additive"] boolValue];
 bool changed=false;
 publishArrangement([&]() noexcept {
 for(unsigned i=0;i<engine.voices.size();i++){
  auto &armed=engine.voices[i]->armed;
  bool next=i==index?on:armed&&!exclusive;
  if(armed!=next){armed=next;changed=true;}
 }
 if(changed)engine.publishArms();
 });
 if(changed)++documentRevision;
 if(on)[studio focusRow:index];
 syncRecordingUI();
}
static NSDictionary *audioCommand(NSDictionary *q,NSString *client){
 expect(!recording,@"busy",@"Finish recording before changing audio routing");
 NSString *op=q[@"op"];
 bool midi=[op isEqual:@"midi-add"];
 if(midi||[op isEqual:@"audio-add"]){
  checkFields(q,@[]);
  require(!q[@"track"]&&engine.voices.size()<32,@"Insert a track within the 32-track limit");
  NSString *name=[NSString stringWithFormat:@"%@ %u",midi?@"MIDI":@"Audio",engine.voices.size()+1];
  auto row=arrangementTrackRow(midi,name);
  insertProjectTrack(row,engine.prepareTrack(row),{client});
 }else if([op isEqual:@"audio-input"]){
  checkFields(q,@[@"enabled"]);
  require(!q[@"track"]&&clipFlag(q[@"enabled"]),@"Provide a boolean enabled flag");
  auto &device=engine.deviceInput;
  if([q[@"enabled"] boolValue]&&!device.available()){
   return scheduleOperation(op,client,^(MediaCompletion done){
    expect(!recording&&canStartImport(),@"busy",@"Wait for the current operation");
    engine.deviceInput.begin(rate,^(NSString *error){
     if(error){
      audioReady(done,[NSException exceptionWithName:@"Input" reason:error userInfo:@{@"code":@"audio_unavailable"}]);
     }else{++documentRevision;audioReady(done,nil);}
    });
   });
  }
  if(![q[@"enabled"] boolValue]&&device.available()){device.close();++documentRevision;}
 }else{
  checkFields(q,@[@"source",@"monitor"]);
  auto &v=*engine.voices[trackIndex(q)];
  auto feed=[@[@"midi",@"external",@"left",@"right",@"resample"] indexOfObject:textField(q,@"source")];
  auto monitor=[@[@"auto",@"in",@"off"] indexOfObject:textField(q,@"monitor")];
  require(v.sampler&&feed!=NSNotFound&&monitor!=NSNotFound,@"Invalid audio route or destination");
  AudioRoute route{AudioFeed(feed),Listen(monitor)};
  if(route.feed==AudioFeed::Master)require(route.monitor==Listen::Off,@"Resampling requires Monitor Off");
  if(route.feed==AudioFeed::Midi)require(!v.audioLane&&route.monitor==Listen::Auto,@"Choose a MIDI-capable sampler and Auto");
  publishArrangement([&]() noexcept {v.route=route;engine.focusTrack();});
  ++documentRevision;
 }
 syncRecordingUI();
 return readProject();
}
#include "MediaResources.mm"
static id dispatchDesktop(NSDictionary *q,NSString *client){
 NSString *op=textField(q,@"op");
 if(headless&&fileOperationPending()&&[operations.lastObject[@"command"] isEqual:@"render"])
  expect([@[@"operation",@"commands",@"control-state"] containsObject:op],@"busy",@"Wait for the render operation");
 if(!headless)expect(![op isEqual:@"render"],@"requires_headless",@"Render in a named headless worker");
 static NSArray *liveOnly=@[@"ui",@"loop-set",@"range-loop",@"play",@"pause",@"stop",@"seek",@"capture",@"sampler-preview",
                            @"audio-input",@"record-start",@"record-stop",@"record-cancel",@"record-commit"];
 if(headless)expect(![liveOnly containsObject:op],@"requires_desktop",@"This command requires a live desktop session");
 if(namedSession()&&[op isEqual:@"quit"]){
  expect(!fileOperationPending()&&canStartImport()&&!recording,@"busy",@"Finish the active operation before closing");
  expect(!dirty,@"unsaved",@"Save the project before closing the session");
 }
 NSArray *files=@[@"region-warp",@"regions-place",@"regions-place-new",@"regions-import",@"project-new",@"project-open",@"project-save",@"project-save-as",@"track-add"];
 if(headless)files=[files arrayByAddingObject:@"render"];
 NSArray *edits=@[@"midi-add",@"audio-add",@"audio-route",@"audio-input",@"record-mode",@"record-start",@"record-stop",@"record-cancel",@"record-commit",@"track-arm",@"automation-edit",@"automation-reset",@"return-add",@"device-edit",@"arrangement-edit",@"selection-set",@"range-select",@"range-clear",@"range-preview",@"range-duplicate",@"loop-set",@"range-loop",@"project-undo",@"project-redo",@"midi-edit",@"midi-undo",@"colors-set",@"colors-undo",@"regions-edit",@"regions-undo",@"track-rename",@"track-remove",@"track-move",@"track-mix",@"send-set",@"sampler-set",@"sampler-preview"];
 NSArray *legacy=@[@"status",@"tracks",@"seek",@"play",@"pause",@"stop",@"tempo",@"panic",@"select",@"clip",@"clip-set",@"clip-double",
                   @"list",@"get",@"set",@"save",@"restore",@"capture",@"quit"];
 if([op isEqual:@"commands"]){
  NSMutableArray *names=[@[@"commands",@"render-check",@"resources",@"record-take",@"record-state",@"automation-targets",@"effects",@"device",@"range-state",@"control-state",@"colors",@"project",@"track",@"operation",@"ui"] mutableCopy];
  [names addObjectsFromArray:files];[names addObjectsFromArray:edits];[names addObjectsFromArray:legacy];
  NSArray *conditional=@[@"audio-input",@"record-start",@"record-stop",@"device-edit",@"project-undo",@"project-redo"];
  if(headless){
   [names removeObjectsInArray:liveOnly];
   NSMutableArray *supported=[edits mutableCopy];
   [supported removeObjectsInArray:liveOnly];edits=supported;
   conditional=@[@"device-edit",@"project-undo",@"project-redo"];
  }
  return @{@"instance":instanceInfo(),@"commands":names,@"async":files,@"conditionalAsync":conditional,@"requiresRevision":[files arrayByAddingObjectsFromArray:edits],
           @"clipRevision":@[@"clip-set",@"clip-double"],@"version":@1,
           @"client":@{@"optional":@YES,@"pattern":clientPattern},
           @"renderLimits":Offline::limits(),@"uiActions":headless?@{}:uiFields(),
           @"fields":@{@"render-check":@[@"startTick?",@"endTick?"],@"render":@[@"path",@"startTick?",@"endTick?"],@"automation-targets":@[@"track",@"target?"],
             @"automation-edit":@[@"track",@"action?",@"target?",@"points?",@"enabled?",@"edits?"],
             @"automation-reset":@[@"track"],@"return-add":@[@"name"],@"effects":@[],@"device":@[@"track",@"device",@"id?"],
             @"device-edit":@[@"track",@"action",@"device?",@"name?",@"type?",@"subtype?",@"manufacturer?",@"index?",@"bypass?",@"id?",@"value?"],
             @"control-state":@[],@"resources":@[],@"region-warp":@[@"track",@"region",@"enabled?",@"bars?",@"bpm?",@"mode?",@"markers?"],
             @"regions-place-new":@[@"path",@"startFrame",@"sourceOffsetFrames?",@"lengthFrames?",@"id?",@"name?"],
             @"regions-place":@[@"track",@"path",@"startFrame",@"sourceOffsetFrames?",@"lengthFrames?",@"id?",@"name?"],
             @"arrangement-edit":@[@"action",@"selectionId",@"track?",@"tick?",@"clipboardId?"],@"selection-set":@[@"selectionId",@"track?",@"tick?",@"clips?",@"all?"],@"range-state":@[],@"range-select":@[@"tracks",@"startTick",@"endTick",@"gridTicks?"],
             @"loop-set":@[@"loopId",@"enabled",@"startTick?",@"endTick?"],
             @"range-loop":@[@"selectionId",@"enabled"],@"range-duplicate":@[@"selectionId",@"destinationTick?"],@"range-preview":@[@"selectionId",@"destinationTick?"],@"range-clear":@[@"selectionId"],
             @"project-undo":@[],@"project-redo":@[],
             @"seek":@[@"tick"],@"regions-import":@[@"path",@"discard?"],@"regions-edit":@[@"edits?",@"loopFrames?",@"gridTicks?"],
             @"midi-edit":@[@"track",@"action",@"id?",@"newId?",@"name?",@"startTick?",@"bars?",@"durationTicks?",@"notes?",@"enabled?",@"loop?"],@"midi-undo":@[],
             @"colors":@[],@"colors-set":@[@"edits"],@"colors-undo":@[],@"regions-undo":@[],@"ui":@[@"action",@"revision?"],@"project-open":@[@"path",@"discard?"],@"project-new":@[@"discard?"],@"project-save-as":@[@"path"],
             @"track-add":@[@"kind",@"source"],@"track-rename":@[@"track",@"name"],@"track-move":@[@"track",@"index"],
             @"track":@[@"track"],@"track-remove":@[@"track"],@"sampler-preview":@[@"track",@"slice"],
             @"send-set":@[@"track",@"target",@"gain"],
             @"record-mode":@[@"mode"],@"record-take":@[],@"record-start":@[@"mode?",@"loopId?"],@"record-stop":@[],@"record-cancel":@[],@"record-commit":@[@"startTick?",@"atCursor?"],@"record-state":@[],
             @"midi-add":@[],@"audio-add":@[],@"audio-route":@[@"track",@"source",@"monitor"],@"audio-input":@[@"enabled"],
             @"track-arm":@[@"track",@"armed",@"additive?"],
             @"track-mix":@[@"track",@"gain?",@"pan?",@"mute?",@"solo?",@"loop?",@"duration?",@"beats?",@"ease?"],
             @"sampler-set":@[@"track",@"cuts?",@"divisions?",@"rootKey?",@"choke?"],@"operation":@[@"operation"]}};
 }
 if([op isEqual:@"render-check"]){
  checkFields(q,@[@"startTick",@"endTick"]);
  return renderRange(q).describe(projectRevision());
 }
 if([op isEqual:@"automation-targets"])return automationTargets(q);
 if([op isEqual:@"effects"]){checkFields(q,@[]);return @{@"effects":effectCatalog()};}
 if([op isEqual:@"device"]){
  checkFields(q,@[@"device",@"id"]);
  unsigned i=trackIndex(q);
  auto &rack=engine.voices[i]->rack;
  unsigned slot=rack.index(textField(q,@"device"));
  auto &fx=*rack.devices[slot];
  if(q[@"id"]){
   require(integerIn(q[@"id"],0,UINT32_MAX),@"Invalid parameter ID");
   return fx.au.readParam([q[@"id"] unsignedIntValue]);
  }
  NSMutableDictionary *result=[rack.describe(engine.project.tracks[i][@"inserts"])[slot] mutableCopy];
  result[@"revision"]=projectRevision();result[@"parameters"]=fx.au.params;
  result[@"tailSeconds"]=@(fx.tailSeconds());
  return result;
 }
 if([op isEqual:@"resources"]){checkFields(q,@[]);return mediaResources();}
 if([op isEqual:@"range-state"]){checkFields(q,@[]);return rangeState();}
 if([op isEqual:@"control-state"]){
  checkFields(q,@[]);
  return @{@"last":lastExternalAction()?:NSNull.null};
 }
 if([op isEqual:@"ui"])return uiCommand(q,client);
 if([op isEqual:@"operation"]){
  NSString *token=textField(q,@"operation");
  if(auto receipt=operationReceipt(token))return receipt;
  expect(false,@"not_found",@"Unknown or expired operation");
 }
 if([op isEqual:@"colors"])return colorPalette();
 if([op isEqual:@"record-take"]){
  checkFields(q,@[]);
  expect(bool(lastRecording),@"not_found",@"No completed MIDI performance in this session");
  return @{@"revision":projectRevision(),@"take":takeState(*lastRecording,false,true)};
 }
 if([op isEqual:@"record-state"]){
  checkFields(q,@[]);
  return @{@"revision":projectRevision(),@"recording":recordingState(true)};
 }
 if([op isEqual:@"project"])return readProject();
 if([op isEqual:@"track"])return readTrack(trackIndex(q),true);
 if([legacy containsObject:op]){
  if(q[@"track"]&&[@[@"set",@"get",@"list",@"save",@"restore"] containsObject:op])
   expect([engine.project.selected isEqual:q[@"track"]],@"conflict",@"Selected instrument changed");
  if([op isEqual:@"clip-set"]||[op isEqual:@"clip-double"])
   expect([engine.voices[trackIndex(q)]->revision isEqual:q[@"revision"]],@"conflict",@"Read clip again before editing");
  if([op isEqual:@"set"])require([q[@"value"] isKindOfClass:NSNumber.class]&&!clipFlag(q[@"value"]),@"Expected a numeric value");
  if([op isEqual:@"set"]||[op isEqual:@"get"])
   require(integerIn(q[@"id"],0,UINT32_MAX),@"Invalid parameter ID");
  if(q[@"revision"]&&![op hasPrefix:@"clip"])
   expect([projectRevision() isEqual:q[@"revision"]],@"conflict",@"Read project again before editing");
  if([op isEqual:@"set"]){
   require(engine.current()!=nullptr,@"Select an instrument track first");
   return commitParameter(engine.selected(),[q[@"id"] unsignedIntValue],[q[@"value"] floatValue],{client});
  }
  if([op isEqual:@"tempo"]&&integerIn(q[@"bpm"],30,300)&&needsWarpTempo([q[@"bpm"] unsignedIntValue])){
   expect(!fileOperationPending()&&canStartImport(),@"busy",@"Wait for active media preparation");
   return scheduleOperation(op,client,^(MediaCompletion done){prepareWarpTempo([q[@"bpm"] unsignedIntValue],client,done);});
  }
  return legacyCommand(q,client);
 }
 expect([files containsObject:op]||[edits containsObject:op],@"unknown_command",@"Unknown command. Use commands for discovery.");
 expect([projectRevision() isEqual:q[@"revision"]],@"conflict",@"Missing or stale revision. Read project again before editing.");
 expect(!fileOperationPending(),@"busy",@"Wait for the active file operation");
 if([op isEqual:@"midi-add"]||[op hasPrefix:@"audio-"])return audioCommand(q,client);
 if([op hasPrefix:@"record-"])return recordCommand(q,client);
 if([op isEqual:@"track-arm"]){armTrack(q);return readProject();}
 if(recording&&[files containsObject:op])expect(false,@"busy",@"Finish or discard the take first");
 if([op isEqual:@"return-add"]){
  expect(!recording,@"busy",@"Finish or discard the take first");
  checkFields(q,@[@"name"]);
  NSString *name=[textField(q,@"name") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  require(!q[@"track"]&&name.length,@"Provide a return name");
  NSMutableDictionary *row=[[RelayProject newTrack:@"Return" kind:@"return"] mutableCopy];
  row[@"name"]=name;row[@"gain"]=@1;
  insertProjectTrack(row,engine.prepareTrack(row),{client});
  return readProject();
 }
 if([op isEqual:@"device-edit"])return deviceCommand(q,client);
 if([files containsObject:op])return fileCommand(q,client);
 if([op isEqual:@"arrangement-edit"])return ArrangementEdit::command(q,client);
 if([op isEqual:@"selection-set"]){setSelection(q);return rangeState();}
 if([op hasPrefix:@"range-"]||[op isEqual:@"loop-set"])return rangeCommand(q,client);
 if([op hasSuffix:@"-undo"]||[op isEqual:@"project-redo"]){
  checkFields(q,@[]);
  auto receipt=replayEdit([op isEqual:@"project-redo"],[op hasPrefix:@"project-"]?nil:[op componentsSeparatedByString:@"-"].firstObject,client);
  if(receipt)return receipt;
 }else if([op isEqual:@"midi-edit"])editMidi(q,{client});
 else if([op isEqual:@"automation-edit"]||[op isEqual:@"automation-reset"])editAutomation(q,{client});
 else if([op isEqual:@"send-set"])editSend(q,{client});
 else if([op isEqual:@"colors-set"])editColors(q,{client});
 else if([op isEqual:@"regions-edit"])editRegions(q,{client});
 else editTrack(q,trackIndex(q),{client});
 return readProject();
}
static id desktopCommand(NSDictionary *q){
 @try{return dispatchDesktop(q,nil);}
 @catch(NSException *e){return controlError(e);}
}
