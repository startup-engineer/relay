// AppKit-only control surface. Resolve targets against the current document
// on the main thread. Revealing a strip never selects a MIDI destination.
static NSDictionary *uiFields(){
 static NSDictionary *fields=@{
  @"state":@[],@"grid":@[@"step",@"snap",@"triplet",@"adaptive"],@"automation":@[@"mode",@"track",@"target"],@"region":@[@"track",@"region"],@"cancel":@[],@"fit":@[@"duration",@"beats",@"ease"],@"follow":@[@"mode"],
  @"reveal":@[@"track",@"align",@"duration",@"beats",@"ease"],@"zoom":@[@"tick",@"span",@"track",@"align",@"duration",@"beats",@"ease"],
  @"pan":@[@"tick",@"track",@"align",@"duration",@"beats",@"ease"],@"editor":@[@"mode"],
  @"waveform":@[@"mode",@"start",@"count",@"duration",@"beats",@"ease"],@"plugin":@[@"track",@"mode"]};
 return fields;
}
static unsigned uiTrack(NSString *target){
 auto tracks=engine.project.tracks;
 NSUInteger index=[[tracks valueForKey:@"id"] indexOfObject:target];
 if(index!=NSNotFound)return unsigned(index);
 for(unsigned i=0;i<tracks.count;i++)if([tracks[i][@"name"] isEqual:target]){
  expect(index==NSNotFound,@"ambiguous",@"Multiple tracks match. Use a track ID.");
  index=i;
 }
 expect(index!=NSNotFound,@"not_found",@"Unknown track");
 return unsigned(index);
}
static void showPlugin(Track &track,bool open){
 require(track.instrument.unit,@"Choose an instrument track");
 if(!open)[track.window orderOut:nil];
 else if(!track.window)track.window=track.instrument.editor();
 else [track.window makeKeyAndOrderFront:nil];
}
static NSArray *uiRect(NSRect r){return @[@(r.origin.x),@(r.origin.y),@(r.size.width),@(r.size.height)];}
static NSDictionary *uiState(){
 NSRect visible=scroll.documentVisibleRect;
 NSMutableArray *rows=[NSMutableArray array];
 for(TrackStrip *row in scroll.rows){
  unsigned i=row.wave.index;
  NSDictionary *track=engine.project.tracks[i];
  [rows addObject:@{@"id":track[@"id"],@"name":track[@"name"],
    @"automationTarget":row.automationTarget?:NSNull.null,@"frame":uiRect([row convertRect:row.bounds toView:mainWindow.contentView]),
    @"visible":@(NSIntersectsRect(visible,row.frame)),@"plugin":@(engine.voices[i]->window.visible)}];
 }
 WaveView wave=[editorPanel visibleFrames];
 return @{@"automationMode":@(automationMode),@"motions":activeMotions(),@"revision":projectRevision(),@"selected":engine.project.selected?:@"",
   @"loopBrace":loopBrace,@"auditionLoop":activeLoop()?:NSNull.null,@"rangeSelection":rangeSelection?:NSNull.null,@"regionSelection":regionSelection?:NSNull.null,@"window":uiRect(mainWindow.frame),@"arrangement":uiRect(scroll.frame),
   @"scrollY":@(visible.origin.y),@"tracks":rows,
   @"grid":@{@"step":@(editGrid.step),@"snap":@(editGrid.snap),@"triplet":@(editGrid.triplet),
             @"adaptive":@(editGrid.adaptive),@"gridTicks":@(arrangementGrid())},
   @"tick":@(ruler.first),@"span":@(ruler.duration),@"follow":@(ruler.following),
   @"editor":showingDevices()?@"devices":!roll.hidden?@"sequencer":!editorPanel.hidden?@"sampler":@"closed",
   @"waveform":editorPanel.hidden?@{}:@{@"start":@(wave.start),@"count":@(wave.count)}};
}
static void scrollTracks(double y){
 NSClipView *clip=scroll.contentView;
 [clip scrollToPoint:NSMakePoint(0,y)];
 [scroll reflectScrolledClipView:clip];
}
static double revealOffset(NSDictionary *q){
 unsigned i=uiTrack(textField(q,@"track"));
 NSString *align=q[@"align"]?:@"center";
 require([@[@"top",@"center",@"bottom"] containsObject:align],@"Use top, center or bottom");
 double extra=NSHeight(scroll.contentView.bounds)-Layout::row;
 double y=NSMinY(scroll.rows[i].frame)-extra*([align isEqual:@"top"]?0:[align isEqual:@"bottom"]?1:.5);
 return std::clamp(y,0.,std::max(0.,NSHeight(scroll.documentView.bounds)-NSHeight(scroll.contentView.bounds)));
}
static NSString *navigate(NSString *action,NSDictionary *q,Timing timing,NSString *client){
 bool reveal=q[@"track"]||[action isEqual:@"reveal"];
 require(!q[@"align"]||reveal,@"Alignment requires a track");
 double y=reveal?revealOffset(q):scroll.documentVisibleRect.origin.y;
 Timeline view{ruler.first,ruler.duration};
 if([action isEqual:@"fit"])view={0,arrangementLength()};
 else if(![action isEqual:@"reveal"]){
  require(trackNumberIn(q[@"tick"],0,UINT32_MAX),@"Provide a nonnegative start tick");
  view.first=[q[@"tick"] doubleValue];
  if([action isEqual:@"zoom"]){
   require(trackNumberIn(q[@"span"],BeatClock::ppq,[ruler maximumDuration]),@"Span outside zoom limits");
   view.duration=[q[@"span"] doubleValue];
  }
 }
 bool horizontal=![action isEqual:@"reveal"];
 Timeline start{ruler.first,ruler.duration};
 double top=scroll.documentVisibleRect.origin.y;
 if(horizontal)ruler.following=NO;
 return transition(ruler,timing,^(double t){
  interpolatingScale=t<1&&start.duration!=view.duration;
  if(horizontal)[ruler setViewport:Timeline{interpolate(start.first,view.first,t),
                                           round(interpolate(start.duration,view.duration,t))}];
  if(reveal)scrollTracks(interpolate(top,y,t));
 },^{interpolatingScale=false;},client);
}
static NSDictionary *uiCommand(NSDictionary *q,NSString *client){
 expect(mainWindow&&scroll&&ruler,@"unavailable",@"No desktop window");
 NSString *action=textField(q,@"action");
 NSArray *fields=uiFields()[action];
 expect(fields!=nil,@"unknown_command",@"See commands.uiActions");
 for(NSString *key in q)require([@[@"key",@"revision",@"op",@"action"] containsObject:key]||[fields containsObject:key],
                                [@"Unexpected UI field: " stringByAppendingString:key]);
 if(q[@"revision"])expect([q[@"revision"] isEqual:projectRevision()],@"conflict",@"Read ui state again");
 if([action isEqual:@"state"])return uiState();
 if([action isEqual:@"grid"]){
  auto grid=editGrid;
  if(q[@"step"]){
   require(integerIn(q[@"step"],grid.smallest,grid.largest),@"Grid step must be 30 to 61440 ticks");
   unsigned step=[q[@"step"] unsignedIntValue];
   require(grid.validStep(step),@"Use a power-of-two multiple of 30 ticks");
   grid.step=step;grid.adaptive=false;
  }
  for(NSString *field in @[@"snap",@"triplet",@"adaptive"])
   require(!q[field]||clipFlag(q[field]),@"Grid toggles require booleans");
  if(q[@"snap"])grid.snap=[q[@"snap"] boolValue];
  if(q[@"triplet"])grid.triplet=[q[@"triplet"] boolValue];
  if(q[@"adaptive"])grid.adaptive=[q[@"adaptive"] boolValue];
  setArrangementGrid(grid);
  return uiState();
 }
 if([action isEqual:@"automation"]){presentAutomation(q);return uiState();}
 if([action isEqual:@"region"]){
  if(!q[@"track"]&&!q[@"region"])selectRegion(nil);
  else{
   auto t=engine.project.tracks[uiTrack(textField(q,@"track"))];
   NSString *key=textField(q,@"region");
   expect([[t[@"regions"] valueForKey:@"id"] containsObject:key],@"not_found",@"Unknown region");
   selectRegion(@{@"track":t[@"id"],@"region":key});
  }
  return uiState();
 }
 Timing timing=transitionTiming(q);
 NSString *operation=nil;
 NSString *mode=q[@"mode"];
 if([action isEqual:@"cancel"]){
  cancelMotion();ruler.following=NO;
 }else if([action isEqual:@"editor"]){
  require(engine.current(),@"Select a track first");
  require([@[@"sampler",@"sequencer",@"devices",@"closed"] containsObject:mode],@"Use sampler, sequencer, devices or closed");
  if([mode isEqual:@"sequencer"])require(!engine.current()->isReturn&&!engine.current()->audioLane,@"Track has no MIDI input");
  if([mode isEqual:@"sampler"])require(engine.current()->sampler&&!engine.current()->audioLane,@"Selected track has no sampler");
  cancelMotion(ruler);cancelMotion(editorPanel);
  presentEditor([mode isEqual:@"sequencer"],[mode isEqual:@"closed"],[mode isEqual:@"devices"]);
 }else if([action isEqual:@"waveform"]){
  require(!editorPanel.hidden&&[editorPanel track],@"Open the selected sampler first");
  WaveView from=[editorPanel visibleFrames],to;
  NSInteger preset=-1;
  if([mode isEqual:@"range"]){
   unsigned total=engine.current()->length();
   require(integerIn(q[@"start"],0,total)&&integerIn(q[@"count"],1,total-[q[@"start"] unsignedIntValue]),@"Invalid frame range");
   to={[q[@"start"] unsignedIntValue],[q[@"count"] unsignedIntValue]};
  }else{
   NSUInteger index=[@[@"full",@"slice",@"attack"] indexOfObject:mode];
   require(index!=NSNotFound&&!q[@"start"]&&!q[@"count"],@"Use full, slice, attack or range");
   preset=index;to=[editorPanel framesForZoom:index];
  }
  operation=transition(editorPanel,timing,^(double t){
   unsigned start=unsigned(round(interpolate(from.start,to.start,t)));
   unsigned end=unsigned(round(interpolate(from.start+from.count,to.start+to.count,t)));
   [editorPanel showFrames:WaveView{start,std::max(1u,end-start)}];
   if(t>=1&&preset>=0)[editorPanel showZoom:preset];
  },nil,client);
 }else if([action isEqual:@"plugin"]){
  require([@[@"open",@"close"] containsObject:mode],@"Use open or close");
  showPlugin(*engine.voices[uiTrack(textField(q,@"track"))],[mode isEqual:@"open"]);
 }else if([action isEqual:@"follow"]){
  require([@[@"on",@"off"] containsObject:mode],@"Use on or off");
  cancelMotion(ruler);
  ruler.following=[mode isEqual:@"on"];
  [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
 }else operation=navigate(action,q,timing,client);
 if(operation)return motionReceipt(operation);
 return uiState();
}
