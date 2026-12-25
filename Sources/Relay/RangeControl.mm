#include "ArrangementRange.h"

static NSDictionary *rangeState(){
 return @{@"revision":projectRevision(),@"auditionLoop":auditionLoop?:NSNull.null,@"rangeSelection":rangeSelection?:NSNull.null};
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
 rangeSelection=@{@"tracks":[tracks copy],@"startTick":@(start),@"endTick":@(end),
                  @"selectionId":NSUUID.UUID.UUIDString};
 refreshRangeUI();
}

static ArrangementRange::Plan planRange(uint64_t destination){
 auto operation=[[NSUUID alloc]initWithUUIDString:rangeSelection[@"selectionId"]];
 auto plan=ArrangementRange::duplicate(engine.project.document,rangeSelection[@"tracks"],
  {[rangeSelection[@"startTick"] unsignedLongLongValue],[rangeSelection[@"endTick"] unsignedLongLongValue],destination},
  0,operation);
 if(plan.error){
  static NSDictionary *messages=@{
   @"overlapping_ranges":@"The destination overlaps the original selection.",
   @"partial_midi":@"Select whole MIDI clips before duplicating.",
   @"audio_collision":@"The destination contains audio.",
   @"midi_collision":@"The destination contains a MIDI clip.",
   @"full_source_loop":@"Convert the full sample loop to regions first.",
   @"audio_loop_crossing":@"The selection or copy exceeds the audio arrangement loop.",
   @"midi_loop_crossing":@"The selection or copy crosses a repeating MIDI lane.",
   @"unplaced_midi":@"Choose Arrange MIDI Clip before duplicating.",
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

static void startAudition(){
 require(!isRecording(),@"Finish recording before looping");
 require(rangeSelection!=nil,@"Select a time range first");
 BeatClock clock{rate,double(engine.transport.bpm())};
 auto start=clock.frame([rangeSelection[@"startTick"] unsignedLongLongValue]);
 auto end=clock.frame([rangeSelection[@"endTick"] unsignedLongLongValue]);
 expect(engine.audio.retry(),@"audio_unavailable",@"Could not restart audio");
 require(engine.transport.playLoop(start,end),@"Choose a loop of at least 4096 frames within the transport timeline");
 auditionLoop=@{@"selectionId":rangeSelection[@"selectionId"],@"startTick":rangeSelection[@"startTick"],
                @"endTick":rangeSelection[@"endTick"]};
 [header syncMode];
 refreshRangeUI();
}

static void rangeAction(NSString *action){
 if(isRecording()&&([action isEqual:@"loop"]||([action isEqual:@"clear"]&&auditionLoop)))
  expect(false,@"busy",@"Finish recording before changing the loop");
 expect(!fileOperationPending(),@"busy",@"Wait for the active file operation");
 if([action isEqual:@"clear"]){clearAudition();clearRange();return;}
 if([action isEqual:@"loop"]){
  if(auditionLoop)clearAudition();else startAudition();
  return;
 }
 require([action isEqual:@"duplicate"]&&rangeSelection,@"Select a time range first");
 duplicateRange(planRange([rangeSelection[@"endTick"] unsignedLongLongValue]),nil);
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
 if([op isEqual:@"range-loop"]){
  expect(!isRecording(),@"busy",@"Finish recording before changing the loop");
  checkFields(q,@[@"enabled",@"selectionId"]);
  require(clipFlag(q[@"enabled"]),@"Expected boolean enabled");
  bool enable=[q[@"enabled"] boolValue];
  NSDictionary *target=enable?rangeSelection:auditionLoop;
  expect([target[@"selectionId"] isEqual:q[@"selectionId"]],@"conflict",@"Read the range and loop again");
  if(enable)startAudition();else clearAudition();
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
