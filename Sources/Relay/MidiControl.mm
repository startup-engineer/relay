static void editMidi(NSDictionary *q,HistoryEdit edit);
// The UI, clip-set and project-revision edits all publish one validated lane.
// A history entry owns the previous immutable document, never a render pointer.
static void commitMidi(unsigned i,NSDictionary *lane,NSString *focus,HistoryEdit edit){
 auto row=engine.project.tracks[i];
 auto &track=*engine.voices[i];
 auto previous=@{@"track":row[@"id"],@"midi":row[@"clip"]?:NSNull.null,
                 @"focus":track.editingClip?:NSNull.null};
 engine.setClip(i,lane);
 track.editingClip=focus;
 if(clipCue.kind==ClipCue::Midi&&[clipCue.track isEqual:row[@"id"]]&&!clipCue.frame())clipCue={};
 [scroll.rows[i] wave].needsDisplay=YES;
 history.commit(edit,@"midi",previous,@"Updated MIDI clips",[](HistoryEdit e){editMidi(nil,e);});
}
static void editMidi(NSDictionary *q,HistoryEdit edit={}){
 if(NSDictionary *last=edit.entry){
  commitMidi(trackIndex(last),last[@"midi"]==NSNull.null?nil:last[@"midi"],last[@"focus"]==NSNull.null?nil:last[@"focus"],edit);
  [roll bind];return;
 }
 unsigned i=trackIndex(q);
 auto t=engine.project.tracks[i];
 NSDictionary *old=t[@"clip"]?:emptyClip();
 NSArray *placements=old[@"placements"];
 NSMutableArray *parts=[placements mutableCopy]?:[NSMutableArray array];
 if(!placements&&[old[@"notes"] count]){
  NSMutableDictionary *original=[old mutableCopy];
  [original removeObjectForKey:@"loop"];
  [original addEntriesFromDictionary:@{@"startTick":@0,@"name":t[@"name"],@"id":@"original"}];
  [parts addObject:original];
 }
 NSString *action=textField(q,@"action");
 NSDictionary *fields=@{@"add":@[@"id",@"name",@"startTick",@"bars",@"durationTicks",@"enabled",@"notes"],
   @"move":@[@"id",@"startTick"],@"duplicate":@[@"id",@"newId",@"name",@"startTick"],
   @"update":@[@"id",@"name",@"bars",@"durationTicks",@"enabled",@"notes"],@"delete":@[@"id"],
   @"lane":@[@"loop",@"bars",@"enabled"],@"arrange":@[]};
 require(fields[action],@"Unknown MIDI action");
 checkFields(q,[fields[action] arrayByAddingObject:@"action"]);
 NSString *focus=engine.voices[i]->editingClip;
 bool add=[action isEqual:@"add"],duplicate=[action isEqual:@"duplicate"];
 NSNumber *bars=old[@"bars"],*enabled=placements?old[@"enabled"]:@YES;
 if([action isEqual:@"lane"]){
  require(placements&& (q[@"bars"]||q[@"loop"]||q[@"enabled"]),@"Arrange a MIDI clip before setting lane options");
  require(!q[@"loop"]||(clipFlag(q[@"loop"])&&![q[@"loop"] boolValue]),@"Use durationTicks on a placement to repeat its source");
  bars=q[@"bars"]?:bars;enabled=q[@"enabled"]?:enabled;
 }else if([action isEqual:@"arrange"]){
  require(!placements&&parts.count,@"Choose a populated single clip");
  focus=@"original";
 }else{
  NSMutableDictionary *part;
  if(add){
   part=[@{@"id":q[@"id"]?:NSUUID.UUID.UUIDString,@"name":t[@"name"],@"bars":@1,
           @"notes":@[],@"enabled":@YES} mutableCopy];
  }else{
   NSUInteger index=[[parts valueForKey:@"id"] indexOfObject:textField(q,@"id")];
   expect(index!=NSNotFound,@"not_found",@"Unknown MIDI clip");
   part=[parts[index] mutableCopy];
   if(duplicate)part[@"id"]=q[@"newId"]?:NSUUID.UUID.UUIDString;
   else [parts removeObjectAtIndex:index];
  }
  if([action isEqual:@"delete"]){
   if([focus isEqual:part[@"id"]])focus=nil;
  }else{
   if(add||duplicate||[action isEqual:@"move"])
    require(integerIn(q[@"startTick"],0,UINT32_MAX),@"Provide startTick");
   for(NSString *key in @[@"name",@"startTick",@"bars",@"durationTicks",@"enabled",@"notes"])if(q[key])part[key]=q[key];
   require(integerIn(part[@"bars"],1,16),@"MIDI clips span 1–16 bars");
   if(part[@"durationTicks"]){
    if(part[@"durationTicks"]==NSNull.null)[part removeObjectForKey:@"durationTicks"];
    else require(integerIn(part[@"durationTicks"],1,maxSourcePasses*BeatClock::bar),@"Provide a positive durationTicks up to 4500 bars or null for one source pass");
   }
   uint64_t end=[part[@"startTick"] unsignedLongLongValue]+midiDurationTicks(part);
   bars=@(std::max<uint64_t>(bars.unsignedIntValue,(end+BeatClock::bar-1)/BeatClock::bar));
   NSUInteger position=[parts indexOfObject:part inSortedRange:NSMakeRange(0,parts.count)
       options:NSBinarySearchingInsertionIndex usingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"startTick"] compare:b[@"startTick"]];
       }];
   [parts insertObject:part atIndex:position];
   if(!q[@"op"]||!focus)focus=part[@"id"];
  }
 }
 NSDictionary *lane=parts.count?@{@"bars":bars,@"loop":@NO,@"enabled":enabled,@"placements":parts}:nil;
 commitMidi(i,lane,focus,edit);[roll bind];
}
