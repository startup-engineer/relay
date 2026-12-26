static bool submitMidiEdit(NSDictionary *edit,uint64_t revision){
 @try{
  checkRevision(revision);editMidi(edit);
  if([edit[@"action"] isEqual:@"add"]||[edit[@"action"] isEqual:@"duplicate"]){
   unsigned i=trackIndex(edit);
   clipCue={ClipCue::Midi,edit[@"track"],engine.voices[i]->editingClip};
   focusEdit(EditFocus::Midi,i,clipCue.clip);
  }
  return true;
 }
 @catch(NSException *e){showIssue(e.reason);NSBeep();return false;}
}

static NSDictionary *duplicateMidi(NSDictionary *part,NSArray *parts){
 uint64_t length=midiDurationTicks(part);
 uint64_t next=[part[@"startTick"] unsignedLongLongValue]+length;
 for(NSUInteger i=firstMidiPlacement(parts,next);i<parts.count;i++){
  NSDictionary *p=parts[i];
  if([p[@"startTick"] unsignedLongLongValue]>=next+length)break;
  next=[p[@"startTick"] unsignedLongLongValue]+midiDurationTicks(p);
 }
 return @{@"action":@"duplicate",@"id":part[@"id"],@"startTick":@(next)};
}

@implementation ClipLane (MidiEditing)
-(NSRect)midiBand{
 auto &v=*engine.voices[_index];
 NSRect band=self.bounds;
 if(v.regions.active||v.playing){band.size.height/=2;band.origin.y=band.size.height;}
 return band;
}
-(double)midiTick:(NSPoint)p{
 return _first+p.x*_duration/NSWidth(self.bounds);
}
-(NSDictionary*)midiPart:(NSPoint)p{
 if(!NSPointInRect(p,[self midiBand]))return nil;
 NSDictionary *lane=midiLaneForTrack(engine.project.tracks[_index]);
 NSArray *parts=lane[@"placements"];
 if(!parts.count)return nil;
 double tick=[self midiTick:p];
 NSUInteger index=firstMidiPlacement(parts,tick);
 if(index>=parts.count||[parts[index][@"startTick"] doubleValue]>tick)return nil;
 return parts[index];
}
-(void)selectMidi:(NSDictionary*)part{
 selectRegion(nil);
 auto &track=*engine.voices[_index];
 track.editingClip=part[@"id"];
 [studio focusRow:_index];[roll bind];
 self.needsDisplay=YES;
 auto row=engine.project.tracks[_index];
 clipCue={ClipCue::Midi,row[@"id"],part[@"id"]};
 focusEdit(EditFocus::Midi,_index,part[@"id"]);
}
-(BOOL)beginMidi:(NSEvent*)event{
 midiDrag=nil;midiDestination=nil;copyDrag=NO;
 NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
 NSDictionary *part=[self midiPart:p];
 if(!part)return NO;
 [self selectMidi:part];
 if(event.clickCount==2){presentEditor(true);return YES;}
 midiDown=p.x;
 double end=[part[@"startTick"] doubleValue]+midiDurationTicks(part);
 double scale=NSWidth(self.bounds)/_duration;
 midiResize=(end-[self midiTick:p])*scale<std::min(6.,midiDurationTicks(part)*scale*.25);
 midiDrag=part;dragRevision=documentRevision;dragToken=selectionToken;dragTrack=nil;
 return YES;
}
-(void)dragMidi:(NSEvent*)event{
 auto pointer=[self convertPoint:event.locationInWindow fromView:nil];
 double dx=pointer.x-midiDown;
 if(!midiDestination&&fabs(dx)<2&&(midiResize||(pointer.y>=0&&pointer.y<Layout::row)))return;
 copyDrag=!midiResize&&(event.modifierFlags&NSEventModifierFlagOption);
 ruler.following=NO;
 double start=[midiDrag[@"startTick"] doubleValue];
 double dest=start+dx*_duration/NSWidth(self.bounds)+(midiResize?midiDurationTicks(midiDrag):0);
 unsigned grid=snapGrid(event.modifierFlags);
 auto tick=BeatClock::snap(std::llround(std::max(0.,dest)),grid);
 if(!midiResize){
  if(fabs(dx)<2)tick=uint64_t(start);
  double scale=NSWidth(self.bounds)/_duration;
  [self previewTransfer:event x:(tick-_first)*scale width:midiDurationTicks(midiDrag)*scale];
 }
 midiDestination=midiResize?@(std::max(1.,tick-start)):@(tick);
 self.needsDisplay=YES;
}
-(void)finishMidi{
 transferPreview.hidden=YES;
 if(midiDestination&&_index<engine.voices.size()&&dragToken==selectionToken){
  NSString *track=engine.project.tracks[_index][@"id"];
  if(!midiResize&&(copyDrag||![track isEqual:dragTrack])){
   @try{if(dragTrack)transferClip(dragTrack,midiDestination.unsignedLongLongValue,false,copyDrag,dragRevision);}
   @catch(NSException *e){showIssue(e.reason);}
  }else if(midiResize){
   if(midiDestination.unsignedLongLongValue!=midiDurationTicks(midiDrag))
    submitMidiEdit(@{@"track":track,@"action":@"update",@"id":midiDrag[@"id"],@"durationTicks":midiDestination},dragRevision);
  }else if(![midiDestination isEqual:midiDrag[@"startTick"]])
   submitMidiEdit(@{@"track":track,@"action":@"move",@"id":midiDrag[@"id"],@"startTick":midiDestination},dragRevision);
 }
 midiDrag=nil;midiDestination=nil;self.needsDisplay=YES;
}
-(void)drawMidiSelection{
 if(_index>=engine.voices.size()||engine.selected()!=_index)return;
 NSDictionary *active=[roll boundPlacement];
 if(!active)return;
 NSRect band=[self midiBand];
 double scale=NSWidth(band)/_duration;
 double width=scale*(midiDestination&&midiResize?midiDestination.doubleValue:midiDurationTicks(active));
 if(width<2)return;
 double start=midiDestination&&!midiResize?midiDestination.doubleValue:[active[@"startTick"] doubleValue];
 [ink(midiDestination?RelayStyle::Accent:Layout::graphite)setFill];
 NSFrameRectWithWidth(NSMakeRect((start-_first)*scale,NSMinY(band),width,NSHeight(band)),.8);
}
-(void)addMidiActions:(NSMenu*)menu at:(NSPoint)point{
 NSDictionary *t=engine.project.tracks[_index],*lane=midiLaneForTrack(t);
 NSDictionary *part=[self midiPart:point];
 NSArray *parts=lane[@"placements"];
 if(part)[self selectMidi:part];
 [menu addItem:NSMenuItem.separatorItem];
 auto item=[&](NSString *title,NSDictionary *values){
  NSMutableDictionary *edit=[values mutableCopy];edit[@"track"]=t[@"id"];
  auto action=[menu addItemWithTitle:title action:@selector(midiAction:) keyEquivalent:@""];
  action.target=self;action.representedObject=@{@"revision":@(documentRevision),@"edit":edit};
 };
 if(part){
  uint64_t length=midiDurationTicks(part);
  item(@"Repeat MIDI Source Once More",@{@"action":@"update",@"id":part[@"id"],
                                         @"durationTicks":@(length+[part[@"bars"] unsignedIntValue]*BeatClock::bar)});
  if(part[@"durationTicks"])
   item(@"Reset MIDI Length",@{@"action":@"update",@"id":part[@"id"],@"durationTicks":NSNull.null});
  item(@"Duplicate MIDI Clip",duplicateMidi(part,parts));
  item(@"Delete MIDI Clip",@{@"action":@"delete",@"id":part[@"id"]});
 }else{
  double tick=[self midiTick:point];
  item(@"New MIDI Clip Here",@{@"action":@"add",@"startTick":@(BeatClock::snap(std::llround(tick),snapGrid(0)))});
 }
}
-(void)midiAction:(NSMenuItem*)sender{
 NSDictionary *q=sender.representedObject;
 submitMidiEdit(q[@"edit"],[q[@"revision"] unsignedLongLongValue]);
}
@end
