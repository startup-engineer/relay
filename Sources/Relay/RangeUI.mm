// Preview is transient. Only mouse-up submits a range to the shared domain.
static NSDictionary *rangePreview;
static NSSet *rangeTracks;

static NSRect rangeBox(NSDictionary *range,Timeline view,CGFloat width){
 auto x=[&](NSString *key){return width*std::clamp(view.fraction([range[key] doubleValue]),0.,1.);};
 CGFloat left=x(@"startTick"),right=x(@"endTick");
 return NSMakeRect(left,0,right-left,Layout::row);
}
static void drawRangeRuler(Timeline view,CGFloat width){
 auto range=rangePreview?:rangeSelection;
 if(!range)return;
 auto box=rangeBox(range,view,width);
 Layout::fill(NSMakeRect(Layout::sidebar+box.origin.x,22,box.size.width,2),Layout::graphite);
}
static void refreshBrace(){
 loopKey.state=activeLoop()?NSControlStateValueOn:NSControlStateValueOff;
 ruler.needsDisplay=YES;
}
static void refreshRangeUI(){
 auto range=rangePreview?:rangeSelection;
 rangeTracks=range?[NSSet setWithArray:range[@"tracks"]]:nil;
 ruler.needsDisplay=YES;
 static NSDictionary *previous;
 for(TrackStrip *strip in scroll.rows){
  auto wave=strip.wave;
  [wave syncRange];
  if(previous!=selectedLanes&&wave.index<engine.voices.size()){
   NSString *key=engine.project.tracks[wave.index][@"id"];
   if(previous[key]||selectedLanes[key])wave.needsDisplay=YES;
  }
 }
 previous=selectedLanes;
}

@implementation ClipLane (RangeEditing)
-(void)drawClipSet{
 auto row=engine.project.tracks[_index];
 NSDictionary *lanes=selectedLanes[row[@"id"]];
 BeatClock clock{[engine.project.arrangement[@"sampleRate"] doubleValue],double(engine.project.bpm)};
 double scale=NSWidth(self.bounds)/_duration;
 [ink(RelayStyle::Accent)setFill];
 for(NSString *lane in lanes){
  bool audio=[lane isEqual:@"audio"];
  NSRect rect=audio?NSMakeRect(0,0,0,laneHeight(_index)):[self midiBand];
  for(NSDictionary *part in laneParts(row,lane)){
   if(![lanes[lane] containsObject:part[@"id"]])continue;
   double start=audio?clock.tick([part[@"startFrame"] unsignedLongLongValue]):[part[@"startTick"] doubleValue];
   if(start>=_first+_duration)break;
   double length=audio?clock.tick([part[@"lengthFrames"] unsignedLongLongValue]):midiDurationTicks(part);
   if(start+length<=_first)continue;
   rect.origin.x=(start-_first)*scale;rect.size.width=length*scale;
   NSFrameRectWithWidth(rect,1);
  }
 }
}
-(void)cancelRange{rangeDown=nil;}
-(void)syncRange{
 NSDictionary *range=rangePreview?:rangeSelection;
 if(!range&&!rangeTint&&!insertion)return;
 NSRect box=NSZeroRect;
 if(range&&_index<engine.voices.size()&&[rangeTracks containsObject:engine.project.tracks[_index][@"id"]])
  box=rangeBox(range,{_first,_duration},NSWidth(self.bounds));
 if(!range&&insertion&&_index<engine.voices.size()&&[insertion[@"track"] isEqual:engine.project.tracks[_index][@"id"]]){
  double x=([insertion[@"tick"] doubleValue]-_first)/_duration;
  if(x>=0&&x<=1)box=NSMakeRect(floor(x*NSWidth(self.bounds)),0,1,Layout::row);
 }
 if(NSIsEmptyRect(box)){if(rangeTint&&!rangeTint.hidden)rangeTint.hidden=YES;return;}
 // A non-interactive layer above the cached tiles moves without repainting PCM.
 if(!rangeTint){
  rangeTint=[[Playhead alloc]initWithFrame:box];
  rangeTint.wantsLayer=YES;
  rangeTint.layer.backgroundColor=ink(RelayStyle::Accent).CGColor;
  [self addSubview:rangeTint];
 }
 rangeTint.alphaValue=range?.21:1;
 if(!NSEqualRects(rangeTint.frame,box))rangeTint.frame=box;
 if(rangeTint.hidden)rangeTint.hidden=NO;
}
-(BOOL)beginRange:(NSEvent*)event{
 deferredClip=nil;
 if(event.clickCount!=1)return NO;
 if(!(event.modifierFlags&NSEventModifierFlagShift)){
  // Command-click toggles membership on release. Once dragged, the same
  // gesture becomes a free clip move or trim using the original mouse-down.
  NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
  if(event.modifierFlags&NSEventModifierFlagCommand){
   unsigned frame;int edge;
   auto midi=[self midiPart:p],audio=[self hitRegion:p frame:&frame edge:&edge];
   if(midi||audio){
    deferredClip=clipRef(engine.project.tracks[_index][@"id"],midi?@"midi":@"audio",(midi?:audio)[@"id"]);
    rangeDown=event;dragRevision=documentRevision;rangeToken=selectionToken;
    return YES;
   }
  }
  auto &voice=*engine.voices[_index];
  if((voice.regions.active||voice.playing)&&p.y<laneHeight(_index)){
   unsigned frame;int edge;
   if(hitsSource(voice,_first+p.x*_duration/NSWidth(self.bounds))||[self hitRegion:p frame:&frame edge:&edge])return NO;
  }else if([self midiPart:p])return NO;
 }
 rangeDown=event;dragRevision=documentRevision;rangeToken=selectionToken;
 auto x=[self convertPoint:event.locationInWindow fromView:nil].x;
 rangeAnchor=uint64_t(llround(_first+std::clamp(x/NSWidth(self.bounds),0.,1.)*_duration));
 return YES;
}
-(void)dragRange:(NSEvent*)event{
 if(dragRevision!=documentRevision||rangeToken!=selectionToken||
    _index>=scroll.rows.count||scroll.rows[_index].wave!=self){
  rangeDown=nil;rangePreview=nil;refreshRangeUI();
  showIssue(@"Arrangement changed. Select the range again.");return;
 }
 auto point=[self convertPoint:event.locationInWindow fromView:nil];
 auto anchor=[self convertPoint:rangeDown.locationInWindow fromView:nil];
 if(!rangePreview&&fabs(point.x-anchor.x)<2&&(!deferredClip||fabs(point.y-anchor.y)<2))return;
 if(deferredClip){
  auto click=rangeDown;rangeDown=nil;deferredClip=nil;
  [self selectAt:click];[self mouseDragged:event];
  if(event.type==NSEventTypeLeftMouseUp)[self mouseUp:event];
  return;
 }
 ruler.following=NO;
 rangeEnd=uint64_t(llround(_first+std::clamp(point.x/NSWidth(self.bounds),0.,1.)*_duration));
 rangeGrid=snapGrid(event.modifierFlags);
 auto a=BeatClock::snap(rangeAnchor,rangeGrid),b=BeatClock::snap(rangeEnd,rangeGrid);
 auto y=[scroll.documentView convertPoint:event.locationInWindow fromView:nil].y;
 unsigned row=std::clamp(int(floor(y/Layout::row)),0,int(scroll.rows.count)-1);
 auto indices=NSMakeRange(std::min(_index,row),1+std::max(_index,row)-std::min(_index,row));
 NSArray *tracks=[[engine.project.tracks subarrayWithRange:indices] valueForKey:@"id"];
 auto next=@{@"tracks":tracks,@"startTick":@(std::min(a,b)),@"endTick":@(std::max(a,b))};
 if([next isEqual:rangePreview])return;
 rangePreview=next;refreshRangeUI();
}
-(void)finishRange:(NSEvent*)event{
 [self dragRange:event];
 if(!rangeDown)return;
 NSEvent *click=rangeDown;rangeDown=nil;
 if(deferredClip){
  NSMutableArray *refs=[currentClips() mutableCopy];
  if([refs containsObject:deferredClip])[refs removeObject:deferredClip];else [refs addObject:deferredClip];
  deferredClip=nil;
  @try{selectClips(refs);}@catch(NSException *e){showIssue(e.reason);}
  return;
 }
 NSDictionary *draft=rangePreview;rangePreview=nil;
 if(!draft){
  @try{
   unsigned grid=snapGrid(click.modifierFlags);
   auto point=pointAt(engine.project.tracks[_index][@"id"],BeatClock::snap(rangeAnchor,grid));
   if(click.modifierFlags&NSEventModifierFlagShift)extendTo(point);
   else selectPoint(point);
  }@catch(NSException *e){showIssue(e.reason);}
  return;
 }
 @try{
  // Give the domain the original coordinates for a single snap.
  if(![draft[@"startTick"] isEqual:draft[@"endTick"]])
   rangeGesture(draft[@"tracks"],std::min(rangeAnchor,rangeEnd),std::max(rangeAnchor,rangeEnd),rangeGrid);
 }@catch(NSException *e){showIssue(e.reason);NSBeep();}
 refreshRangeUI();
}
@end

static void addRangeItems(NSMenu *menu){
 auto add=[&](NSString *title,NSString *key,NSString *action){
  auto item=[menu addItemWithTitle:title action:@selector(editRange:) keyEquivalent:key];
  item.target=studio;item.representedObject=action;
  item.toolTip=@"Shift-drag across tracks to select a range. Add Option for free timing.";
  return item;
 };
 add(@"Loop Selection",@"l",@"loop");
 add(@"Clear Range",@"\033",@"clear").keyEquivalentModifierMask=0;
}
static bool validateRangeItem(NSMenuItem *item){
 bool loop=[item.representedObject isEqual:@"loop"];
 if(loop)item.state=activeLoop()?NSControlStateValueOn:NSControlStateValueOff;
 if((NSApp.keyWindow&&NSApp.keyWindow!=mainWindow)||mainWindow.attachedSheet||[mainWindow.firstResponder isKindOfClass:NSText.class])return false;
 if(rangePreview)return [item.representedObject isEqual:@"clear"];
 if(fileOperationPending())return false;
 if(loop)return !isRecording();
 return hasSelection()||activeLoop();
}
static void performRangeAction(NSString *action){
 if(rangePreview&&[action isEqual:@"clear"]){
  for(TrackStrip *strip in scroll.rows)[strip.wave cancelRange];
  rangePreview=nil;refreshRangeUI();
  if(!rangeSelection&&!activeLoop())return;
 }
 @try{rangeAction(action);}
 @catch(NSException *e){showIssue(e.reason);NSBeep();}
}
