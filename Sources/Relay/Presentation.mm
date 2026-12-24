// AppKit-only control surface. Resolve targets against the current document
// on the main thread. Revealing a strip never selects a MIDI destination.
static NSDictionary *uiFields(){
 static NSDictionary *fields=@{
  @"state":@[],@"fit":@[],@"follow":@[@"mode"],
  @"reveal":@[@"track",@"align"],@"zoom":@[@"tick",@"span",@"track",@"align"],
  @"pan":@[@"tick",@"track",@"align"],@"editor":@[@"mode"],
  @"waveform":@[@"mode",@"start",@"count"],@"plugin":@[@"track",@"mode"]};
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
    @"frame":uiRect([row convertRect:row.bounds toView:mainWindow.contentView]),
    @"visible":@(NSIntersectsRect(visible,row.frame)),@"plugin":@(engine.voices[i]->window.visible)}];
 }
 WaveView wave=[editorPanel visibleFrames];
 return @{@"revision":projectRevision(),@"selected":engine.project.selected?:@"",
   @"window":uiRect(mainWindow.frame),@"arrangement":uiRect(scroll.frame),
   @"scrollY":@(visible.origin.y),@"tracks":rows,
   @"tick":@(ruler.first),@"span":@(ruler.duration),@"follow":@(ruler.following),
   @"editor":!roll.hidden?@"sequencer":!editorPanel.hidden?@"sampler":@"closed",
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
static void navigate(NSString *action,NSDictionary *q){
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
 if(![action isEqual:@"reveal"]){ruler.following=NO;[ruler setViewport:view];}
 if(reveal)scrollTracks(y);
}
static NSDictionary *uiCommand(NSDictionary *q){
 expect(mainWindow&&scroll&&ruler,@"unavailable",@"No desktop window");
 NSString *action=textField(q,@"action");
 NSArray *fields=uiFields()[action];
 expect(fields!=nil,@"unknown_command",@"See commands.uiActions");
 for(NSString *key in q)require([@[@"key",@"revision",@"op",@"action"] containsObject:key]||[fields containsObject:key],
                                [@"Unexpected UI field: " stringByAppendingString:key]);
 if(q[@"revision"])expect([q[@"revision"] isEqual:projectRevision()],@"conflict",@"Read ui state again");
 if([action isEqual:@"state"])return uiState();
 NSString *mode=q[@"mode"];
 if([action isEqual:@"editor"]){
  require(engine.current(),@"Select a track first");
  require([@[@"sampler",@"sequencer",@"closed"] containsObject:mode],@"Use sampler, sequencer or closed");
  if([mode isEqual:@"sampler"])require(engine.current()->sampler!=nullptr,@"Selected track has no sampler");
  presentEditor([mode isEqual:@"sequencer"],[mode isEqual:@"closed"]);
 }else if([action isEqual:@"waveform"]){
  require(!editorPanel.hidden&&[editorPanel track],@"Open the selected sampler first");
  if([mode isEqual:@"range"]){
   unsigned total=engine.current()->length();
   require(integerIn(q[@"start"],0,total)&&integerIn(q[@"count"],1,total-[q[@"start"] unsignedIntValue]),@"Invalid frame range");
   [editorPanel showFrames:WaveView{[q[@"start"] unsignedIntValue],[q[@"count"] unsignedIntValue]}];
  }else{
   NSUInteger index=[@[@"full",@"slice",@"attack"] indexOfObject:mode];
   require(index!=NSNotFound&&!q[@"start"]&&!q[@"count"],@"Use full, slice, attack or range");
   [editorPanel showZoom:index];[editorPanel zoom:nil];
  }
 }else if([action isEqual:@"plugin"]){
  require([@[@"open",@"close"] containsObject:mode],@"Use open or close");
  showPlugin(*engine.voices[uiTrack(textField(q,@"track"))],[mode isEqual:@"open"]);
 }else if([action isEqual:@"follow"]){
  require([@[@"on",@"off"] containsObject:mode],@"Use on or off");
  ruler.following=[mode isEqual:@"on"];
  [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
 }else navigate(action,q);
 return uiState();
}
