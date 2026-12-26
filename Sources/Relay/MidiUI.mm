static bool submitMidiEdit(NSDictionary *edit,uint64_t revision){
 @try{checkRevision(revision);editMidi(edit);return true;}
 @catch(NSException *e){showIssue(e.reason);NSBeep();return false;}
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
 NSDictionary *lane=engine.project.tracks[_index][@"clip"];
 NSArray *parts=lane[@"placements"];
 if(!parts.count)return nil;
 double period=[lane[@"bars"] doubleValue]*BeatClock::bar;
 double tick=[self midiTick:p];
 if([lane[@"loop"] boolValue])tick=fmod(tick,period);
 NSUInteger index=firstMidiPlacement(parts,tick);
 if(index>=parts.count||[parts[index][@"startTick"] doubleValue]>tick)return nil;
 return parts[index];
}
-(void)selectMidi:(NSDictionary*)part at:(NSPoint)p{
 selectRegion(nil);
 auto &track=*engine.voices[_index];
 track.editingClip=part[@"id"];
 [studio focusRow:_index];[roll bind];
 self.needsDisplay=YES;
 auto row=engine.project.tracks[_index];
 double period=[row[@"clip"][@"bars"] doubleValue]*BeatClock::bar;
 uint64_t repeat=uint64_t([self midiTick:p]/period);
 clipCue={ClipCue::Midi,row[@"id"],part[@"id"],repeat};
}
-(BOOL)beginMidi:(NSEvent*)event{
 midiDrag=nil;midiDestination=nil;
 NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
 NSDictionary *part=[self midiPart:p];
 if(!part)return NO;
 [self selectMidi:part at:p];
 if(event.clickCount==2){presentEditor(true);return YES;}
 midiDown=p.x;
 midiOrigin=clipCue.repeat*[engine.project.tracks[_index][@"clip"][@"bars"] doubleValue]*BeatClock::bar;
 midiDrag=part;dragRevision=documentRevision;
 return YES;
}
-(void)dragMidi:(NSEvent*)event{
 double dx=[self convertPoint:event.locationInWindow fromView:nil].x-midiDown;
 if(!midiDestination&&fabs(dx)<2)return;
 ruler.following=NO;
 double dest=[midiDrag[@"startTick"] doubleValue]+dx*_duration/NSWidth(self.bounds);
 unsigned grid=event.modifierFlags&NSEventModifierFlagOption?1:240;
 midiDestination=@(BeatClock::snap(std::llround(std::max(0.,dest)),grid));
 self.needsDisplay=YES;
}
-(void)finishMidi{
 if(midiDestination&&![midiDestination isEqual:midiDrag[@"startTick"]]&&_index<engine.voices.size())
  submitMidiEdit(@{@"track":engine.project.tracks[_index][@"id"],@"action":@"move",
                   @"id":midiDrag[@"id"],@"startTick":midiDestination},dragRevision);
 midiDrag=nil;midiDestination=nil;self.needsDisplay=YES;
}
-(void)drawMidiSelection{
 if(_index>=engine.voices.size()||engine.selected()!=_index)return;
 NSDictionary *lane=engine.project.tracks[_index][@"clip"];
 NSDictionary *active=[roll boundPlacement];
 if(!active)return;
 NSRect band=[self midiBand];
 double scale=NSWidth(band)/_duration;
 double width=scale*[active[@"bars"] doubleValue]*BeatClock::bar;
 if(width<2)return;
 auto outline=[&](double start,unsigned color){
  [ink(color)setFill];
  NSFrameRectWithWidth(NSMakeRect((start-_first)*scale,NSMinY(band),width,NSHeight(band)),.8);
 };
 if(midiDestination){outline(midiOrigin+midiDestination.doubleValue,RelayStyle::Accent);return;}
 Timeline page{_first,_duration};
 page.cycles([lane[@"bars"] doubleValue]*BeatClock::bar,[lane[@"loop"] boolValue],[&](double origin){
  outline(origin+[active[@"startTick"] doubleValue],Layout::graphite);
 });
}
-(void)addMidiActions:(NSMenu*)menu at:(NSPoint)point{
 NSDictionary *t=engine.project.tracks[_index],*lane=t[@"clip"];
 NSDictionary *part=[self midiPart:point];
 NSArray *parts=lane[@"placements"];
 if(part)[self selectMidi:part at:point];
 [menu addItem:NSMenuItem.separatorItem];
 auto item=[&](NSString *title,NSDictionary *values){
  NSMutableDictionary *edit=[values mutableCopy];edit[@"track"]=t[@"id"];
  auto action=[menu addItemWithTitle:title action:@selector(midiAction:) keyEquivalent:@""];
  action.target=self;action.representedObject=@{@"revision":@(documentRevision),@"edit":edit};
 };
 if(!parts&&[lane[@"notes"] count]){
  item(@"Arrange MIDI Clip",@{@"action":@"arrange"});return;
 }
 if(part){
  uint64_t length=[part[@"bars"] unsignedIntValue]*BeatClock::bar;
  uint64_t next=[part[@"startTick"] unsignedLongLongValue]+length;
  for(NSUInteger i=firstMidiPlacement(parts,next);i<parts.count;i++){
   NSDictionary *p=parts[i];
   uint64_t start=[p[@"startTick"] unsignedLongLongValue];
   if(start>=next+length)break;
   next=start+[p[@"bars"] unsignedIntValue]*BeatClock::bar;
  }
  item(@"Duplicate MIDI Clip",@{@"action":@"duplicate",@"id":part[@"id"],@"startTick":@(next)});
  item(@"Delete MIDI Clip",@{@"action":@"delete",@"id":part[@"id"]});
 }else{
  double tick=[self midiTick:point];
  if(parts&&[lane[@"loop"] boolValue])tick=fmod(tick,[lane[@"bars"] doubleValue]*BeatClock::bar);
  item(@"New MIDI Clip Here",@{@"action":@"add",@"startTick":@(BeatClock::snap(std::llround(tick),240))});
 }
 if(parts){
  auto repeat=[lane[@"loop"] boolValue];
  item(repeat?@"Play MIDI Lane Once":@"Loop MIDI Lane",@{@"action":@"lane",@"loop":@(!repeat)});
 }
}
-(void)midiAction:(NSMenuItem*)sender{
 NSDictionary *q=sender.representedObject;
 NSDictionary *edit=q[@"edit"];
 if(!submitMidiEdit(edit,[q[@"revision"] unsignedLongLongValue]))return;
 if([@[@"add",@"duplicate",@"arrange"] containsObject:edit[@"action"]])
  clipCue={ClipCue::Midi,edit[@"track"],engine.voices[_index]->editingClip,0};
}
@end
