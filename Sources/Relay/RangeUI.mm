// Preview is transient. Only mouse-up submits a range to the shared domain.
static NSDictionary *rangePreview;
static NSSet *rangeTracks;

static NSRect rangeBox(NSDictionary *range,Timeline view){
 auto x=[&](NSString *key){return Layout::lane*std::clamp(view.fraction([range[key] doubleValue]),0.,1.);};
 CGFloat left=x(@"startTick"),right=x(@"endTick");
 return NSMakeRect(left,0,right-left,Layout::row);
}
static void drawRangeRuler(Timeline view){
 auto range=rangePreview?:rangeSelection;
 if(!range)return;
 auto box=rangeBox(range,view);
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
 for(TrackStrip *strip in scroll.rows)[strip.wave syncRange];
}

@implementation ClipLane (RangeEditing)
-(void)cancelRange{rangeDown=nil;}
-(void)syncRange{
 NSDictionary *range=rangePreview?:rangeSelection;
 if(!range&&!rangeTint)return;
 NSRect box=NSZeroRect;
 if(range&&_index<engine.voices.size()&&[rangeTracks containsObject:engine.project.tracks[_index][@"id"]])
  box=rangeBox(range,{_first,_duration});
 if(NSIsEmptyRect(box)){if(rangeTint&&!rangeTint.hidden)rangeTint.hidden=YES;return;}
 // A non-interactive layer above the cached tiles moves without repainting PCM.
 if(!rangeTint){
  rangeTint=[[Playhead alloc]initWithFrame:box];
  rangeTint.wantsLayer=YES;
  rangeTint.layer.backgroundColor=[ink(RelayStyle::Accent) colorWithAlphaComponent:.21].CGColor;
  [self addSubview:rangeTint];
 }
 if(!NSEqualRects(rangeTint.frame,box))rangeTint.frame=box;
 if(rangeTint.hidden)rangeTint.hidden=NO;
}
-(BOOL)beginRange:(NSEvent*)event{
 if(event.clickCount!=1)return NO;
 if(!(event.modifierFlags&NSEventModifierFlagShift)){
  // Only defer a plain click in empty space. Existing clip drags and edge
  // trims retain their original mouse-down behavior.
  NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
  auto &voice=*engine.voices[_index];
  NSDictionary *clip=engine.project.tracks[_index][@"clip"];
  if((voice.regions.active||voice.playing)&&p.y<laneHeight(_index)){
   unsigned frame;int edge;
   if(voice.playing||[self hitRegion:p frame:&frame edge:&edge])return NO;
  }else if([self midiPart:p]||(!clip[@"placements"]&&[clip[@"notes"] count]&&
     ([clip[@"loop"] boolValue]||_first+p.x*_duration/Layout::lane<[clip[@"bars"] doubleValue]*BeatClock::bar)))return NO;
 }
 rangeDown=event;dragRevision=documentRevision;rangeToken=rangeSelection[@"selectionId"];
 auto x=[self convertPoint:event.locationInWindow fromView:nil].x;
 rangeAnchor=uint64_t(llround(_first+std::clamp(x/Layout::lane,0.,1.)*_duration));
 return YES;
}
-(void)dragRange:(NSEvent*)event{
 if(dragRevision!=documentRevision||rangeToken!=rangeSelection[@"selectionId"]||
    _index>=scroll.rows.count||scroll.rows[_index].wave!=self){
  rangeDown=nil;rangePreview=nil;refreshRangeUI();
  showIssue(@"Arrangement changed. Select the range again.");return;
 }
 auto point=[self convertPoint:event.locationInWindow fromView:nil];
 auto anchor=[self convertPoint:rangeDown.locationInWindow fromView:nil];
 if(!rangePreview&&fabs(point.x-anchor.x)<2)return;
 ruler.following=NO;
 rangeEnd=uint64_t(llround(_first+std::clamp(point.x/Layout::lane,0.,1.)*_duration));
 rangeGrid=event.modifierFlags&NSEventModifierFlagOption?0:240;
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
 NSDictionary *draft=rangePreview;rangePreview=nil;
 if(!draft){
  if(!(click.modifierFlags&NSEventModifierFlagShift))[self selectAt:click];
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
 add(@"Duplicate Range",@"d",@"duplicate");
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
 if([item.representedObject isEqual:@"duplicate"])return rangeSelection;
 return rangeSelection||activeLoop();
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
