#include "ArrangementRange.h"
static void rangeGesture(NSArray *,uint64_t,uint64_t,unsigned);
#include "Selection.mm"

static NSDictionary *rangeState();
static void duplicateSelection(NSString *client);
#include "ArrangementEdit.mm"
static NSDictionary *rangeState(){
 return @{@"clipboardId":ArrangementEdit::clipboard.token?:NSNull.null,@"selection":selectionState(),@"revision":projectRevision(),@"loopBrace":loopBrace,@"auditionLoop":activeLoop()?:NSNull.null,@"rangeSelection":rangeSelection?:NSNull.null};
}

static void rangeGesture(NSArray *tracks,uint64_t start,uint64_t end,unsigned gridTicks){
 expect(!fileOperationPending(),@"busy",@"Wait for the active file operation");
 require([tracks isKindOfClass:NSArray.class]&&tracks.count&&tracks.count<=engine.voices.size(),
         @"Choose at least one track");
 NSSet *known=[NSSet setWithArray:[engine.project.tracks valueForKey:@"id"]];
 for(id key in tracks)
  expect([key isKindOfClass:NSString.class]&&[known containsObject:key],@"not_found",@"Unknown range track");
 require([NSSet setWithArray:tracks].count==tracks.count,@"Duplicate track in selection");
 require(start<end&&end<=UINT32_MAX&&gridTicks<=16*BeatClock::bar,@"Invalid range bounds or grid");
 start=BeatClock::snap(start,gridTicks);end=BeatClock::snap(end,gridTicks);
 require(start<end&&end<=UINT32_MAX,@"Select a longer range or use a finer grid");
 selectRegion(nil);
 extensionAnchor=pointAt(tracks.firstObject,start);editFocus={};selectionToken=NSUUID.UUID.UUIDString;
 rangeSelection=@{@"tracks":[tracks copy],@"startTick":@(start),@"endTick":@(end),
                  @"selectionId":selectionToken};
 refreshRangeUI();
}

static ArrangementRange::Plan planRange(uint64_t destination,bool allowPartial=false){
 auto operation=[[NSUUID alloc]initWithUUIDString:rangeSelection[@"selectionId"]];
 BeatClock clock{rate,double(engine.transport.bpm())};
 NSMutableDictionary *sourceEnds=[NSMutableDictionary dictionary];
 for(unsigned i=0;i<engine.voices.size();++i){
  auto &track=*engine.voices[i];
  if(track.playing)sourceEnds[engine.project.tracks[i][@"id"]]=@(clock.lower(track.length()));
 }
 auto plan=ArrangementRange::duplicate(engine.project.document,rangeSelection[@"tracks"],
  {[rangeSelection[@"startTick"] unsignedLongLongValue],[rangeSelection[@"endTick"] unsignedLongLongValue],destination},
  0,operation,sourceEnds,allowPartial?ArrangementEdit::slice:nullptr);
 if(plan.error){
  static NSDictionary *messages=@{
   @"overlapping_ranges":@"The destination overlaps the original selection.",
   @"partial_midi":@"Select whole MIDI clips before duplicating.",
   @"audio_collision":@"The destination contains audio.",
   @"midi_collision":@"The destination contains a MIDI clip.",
   @"full_source_loop":@"Convert the full source to regions first.",
   @"audio_range_limit":@"The selection or copy exceeds the arrangement capacity.",
   @"audio_rounding_conflict":@"The destination is one frame too short at this sample rate.",
   @"region_limit":@"The copy would exceed the region limit.",
   @"empty_range":@"The selected range contains no clips."};
  NSString *message=messages[plan.error]?:@"Cannot duplicate this range.";
  if(plan.track)message=[NSString stringWithFormat:@"%@  (%@)",message,plan.track];
  expect(false,plan.error,message);
 }
 return plan;
}

static void duplicateRange(const ArrangementRange::Plan &plan,NSString *client){
 commitRange(plan.changes,{client});
 rangeGesture(rangeSelection[@"tracks"],plan.ticks.destination,plan.ticks.destinationEnd(),0);
}

static void duplicateSelection(NSString *client){
 duplicateRange(planRange([rangeSelection[@"endTick"] unsignedLongLongValue],true),client);
}

// Editing or toggling a brace does not move the playhead. Only the original
// explicit audition command also starts playback from the selection.
static void setBrace(unsigned first,unsigned end,bool enabled,NSString *selection,bool audition){
 expect(!isRecording()&&!fileOperationPending(),@"busy",@"Finish recording or wait for the active operation");
 BeatClock clock{rate,double(engine.transport.bpm())};
 auto a=clock.frame(first),b=clock.frame(end);
 require(Transport::validLoop(a,b),@"Choose a loop of at least 4096 frames within the transport timeline");
 if(audition)expect(engine.audio.retry(),@"audio_unavailable",@"Could not restart audio");
 if(enabled){
  require(audition?engine.transport.playLoop(a,b):engine.transport.setLoop(a,b),@"Invalid transport loop");
 }else engine.transport.clearLoop();
 loopBrace=braceState(first,end,enabled,selection);
 if(audition)[header syncMode];
 refreshBrace();
}
static void useBrace(NSDictionary *bounds,bool enabled,bool audition=false){
 setBrace([bounds[@"startTick"] unsignedIntValue],[bounds[@"endTick"] unsignedIntValue],
          enabled,bounds==rangeSelection?bounds[@"selectionId"]:nil,audition);
}

static void rangeAction(NSString *action){
 expect(!fileOperationPending(),@"busy",@"Wait for the active file operation");
 if([action isEqual:@"clear"]){
  if(activeLoop())useBrace(loopBrace,false);
  clearRange();return;
 }
 if([action isEqual:@"toggle"]||[action isEqual:@"loop"]){
  auto bounds=[action isEqual:@"loop"]&&rangeSelection?rangeSelection:loopBrace;
  bool same=[bounds[@"startTick"] isEqual:loopBrace[@"startTick"]]&&[bounds[@"endTick"] isEqual:loopBrace[@"endTick"]];
  useBrace(bounds,!same||!activeLoop());
  return;
 }
 require([action isEqual:@"duplicate"]&&rangeSelection,@"Select a time range first");
 duplicateSelection(nil);
}

static NSDictionary *rangeCommand(NSDictionary *q,NSString *client){
 NSString *op=q[@"op"];
 require(!q[@"track"],@"Use tracks for range commands");
 if([op isEqual:@"range-select"]){
  checkFields(q,@[@"tracks",@"startTick",@"endTick",@"gridTicks"]);
  require(integerIn(q[@"startTick"],0,UINT32_MAX)&&integerIn(q[@"endTick"],0,UINT32_MAX)&&
          integerIn(q[@"gridTicks"]?:@0,0,16*BeatClock::bar),@"Expected integer tick positions");
  rangeGesture(q[@"tracks"],[q[@"startTick"] unsignedIntValue],[q[@"endTick"] unsignedIntValue],
               [q[@"gridTicks"] unsignedIntValue]);
  return rangeState();
 }
 if([op isEqual:@"loop-set"]){
  checkFields(q,@[@"enabled",@"loopId",@"startTick",@"endTick"]);
  expect([loopBrace[@"id"] isEqual:q[@"loopId"]],@"conflict",@"Read the loop brace again");
  require(clipFlag(q[@"enabled"]),@"Expected boolean enabled");
  if(q[@"startTick"]||q[@"endTick"]){
   require(integerIn(q[@"startTick"],0,UINT32_MAX)&&integerIn(q[@"endTick"],1,UINT32_MAX),@"Expected both loop bounds");
   setBrace([q[@"startTick"] unsignedIntValue],[q[@"endTick"] unsignedIntValue],[q[@"enabled"] boolValue],nil,false);
  }else useBrace(loopBrace,[q[@"enabled"] boolValue]);
  return rangeState();
 }
 if([op isEqual:@"range-loop"]){
  expect(!isRecording(),@"busy",@"Finish recording before changing the loop");
  checkFields(q,@[@"enabled",@"selectionId"]);
  require(clipFlag(q[@"enabled"]),@"Expected boolean enabled");
  bool enable=[q[@"enabled"] boolValue];
  NSDictionary *target=enable?rangeSelection:activeLoop();
  expect([target[@"selectionId"] isEqual:q[@"selectionId"]],@"conflict",@"Read the range and loop again");
  useBrace(target,enable,enable);
  return rangeState();
 }
 expect([rangeSelection[@"selectionId"] isEqual:q[@"selectionId"]],@"conflict",@"Read the current range selection again");
 if([op isEqual:@"range-clear"]){
  checkFields(q,@[@"selectionId"]);
  clearRange();
  return rangeState();
 }
 checkFields(q,@[@"selectionId",@"destinationTick"]);
 NSNumber *destination=q[@"destinationTick"]?:rangeSelection[@"endTick"];
 require(integerIn(destination,0,UINT32_MAX),@"Invalid destinationTick");
 auto plan=planRange(destination.unsignedIntValue);
 if([op isEqual:@"range-duplicate"])duplicateRange(plan,client);
 NSMutableDictionary *result=[rangeState() mutableCopy];
 result[@"destinationTick"]=@(plan.ticks.destination);
 result[@"destinationEndTick"]=@(plan.ticks.destinationEnd());
 result[@"copies"]=plan.copies;
 return result;
}
