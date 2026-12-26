// During a native resize the content is unchanged. The composition can
// reuse its last Retina raster until the user releases the window edge.
@interface ResizingLane:RetinaTestLane
@property BOOL draggingWindow;
@end
@implementation ResizingLane
-(BOOL)inLiveResize{return self.draggingWindow;}
@end

static void checkLiveResizeCache(){
 auto lane=[[ResizingLane alloc]initWithFrame:NSMakeRect(0,0,Layout::lane,Layout::row)];
 lane.index=0;
 auto bitmap=laneBitmap(NSMakeSize(Layout::lane+400,Layout::row),2,[&]{
  [lane drawRect:lane.bounds];
  assert(lane.paints==1);
  lane.draggingWindow=YES;
  for(int step=1;step<=20;step++){
   [lane setFrameSize:NSMakeSize(Layout::lane+step*20,Layout::row)];
   [lane drawRect:lane.bounds];
  }
  assert(lane.paints==1);
  lane.draggingWindow=NO;
  [lane drawRect:lane.bounds];[lane drawRect:lane.bounds];
  assert(lane.paints==2);
 });
 assert(bitmap);CGImageRelease(bitmap);
}

// Exercise real autoresizing masks and hit tests, without a visible host.
static void checkWindowLayout(){
 assert(mainWindow.styleMask&NSWindowStyleMaskResizable);
 checkLiveResizeCache();
 auto original=mainWindow.contentView.bounds.size;
 auto before=documentRevision;
 auto position=engine.transport.position();
 auto size=[](CGFloat w,CGFloat h,bool collapsed=false){
  [mainWindow setContentSize:NSMakeSize(w,h)];
  auto box=mainWindow.contentView.bounds;
  assert(NSWidth(box)==w&&NSHeight(box)==h);
  assert(NSMaxY(scroll.frame)==h-(collapsed?0:Layout::editorHeight));
  assert(NSMinY(scroll.frame)==Layout::top&&NSWidth(scroll.frame)==w);
  assert(NSWidth(header.frame)==w&&NSMaxX(masterMeter.frame)==w-20);
  assert(NSWidth(masterMeter.frame)>=84&&NSWidth(masterMeter.frame)<=210);
  assert(NSMaxX(picker.frame)<NSMinX(instrumentButton.frame));
  assert(NSMaxX(automationKey.frame)<=NSWidth(automationKey.superview.bounds));
  assert(ruler.laneWidth==w-Layout::sidebar);
  assert(NSWidth(scroll.documentView.frame)==w&&NSMinX(scroll.documentVisibleRect)==0);
  assert(NSHeight(scroll.documentView.frame)>=NSHeight(scroll.frame));
  for(TrackStrip *row in scroll.rows){
   assert(NSWidth(row.frame)==w&&NSMinX(row.wave.frame)==Layout::sidebar);
   assert(NSWidth(row.wave.frame)==ruler.laneWidth);
  }
  for(NSView *panel in @[roll,devicePanel,editorPanel])
   assert(NSMaxY(panel.frame)==h&&NSWidth(panel.frame)==w);
  assert(roll.span==w-16-Roll::x&&editorPanel.span==w-32);
  assert(Roll::column(Roll::pixel(1920,roll.span),roll.span)==1920);
  assert([roll inside:NSMakePoint(w-20,Roll::y+5)]);
  assert(![roll inside:NSMakePoint(w-10,Roll::y+5)]);
 };
 size(Layout::minWidth,Layout::minHeight);
 presentEditor(true);
 size(1452,832);
 presentEditor(false,true);
 size(1182,690,true);
 presentEditor(false,false,true);
 size(1380,790);
 assert(showingDevices());
 NSScrollView *list=nil;
 for(NSView *child in devicePanel.subviews)if([child isKindOfClass:NSScrollView.class])list=(NSScrollView*)child;
 assert(list&&NSMaxX(list.frame)==1380-14&&NSWidth(list.documentView.frame)==NSWidth(list.bounds));
 presentEditor(false);
 [studio refresh]; // Native rows may also be created at a non-default size.
 [ruler setViewport:Timeline{0,7680}];
 scrollTracks(0);
 rangeGesture(@[engine.project.tracks[0][@"id"]],1920,3840,240);
 setAutomationMode(true);
 size(1220,712);
 auto row=scroll.rows[0];
 bool envelope=false,tint=false;
 for(NSView *child in row.subviews)if([child isKindOfClass:AutomationLane.class])
  envelope=NSEqualRects(child.frame,row.wave.frame);
 for(NSView *child in row.wave.subviews)if([child isKindOfClass:Playhead.class])
  tint=NSMinX(child.frame)==ruler.laneWidth/4&&NSWidth(child.frame)==ruler.laneWidth/4;
 assert(envelope);assert(tint);
 setAutomationMode(false);
 BraceDrag brace;
 brace.begin(ruler.laneWidth/2,{0,7680},ruler.laneWidth);
 assert(brace.part==BraceDrag::Right);
 brace.update(ruler.laneWidth*.75,{0,7680},0,ruler.laneWidth);
 assert(brace.end==5760);
 [ruler panPoints:ruler.laneWidth/2];
 assert(ruler.first==3840);
 ruler.first=0;
 assert(documentRevision==before&&engine.transport.position()==position);
 auto mouse=[](NSEventType type){
  auto p=[ruler convertPoint:NSMakePoint(Layout::sidebar+.75*ruler.laneWidth,12) toView:nil];
  return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:0 windowNumber:mainWindow.windowNumber
           context:nil eventNumber:0 clickCount:1 pressure:1];
 };
 [ruler mouseDown:mouse(NSEventTypeLeftMouseDown)];
 [ruler mouseUp:mouse(NSEventTypeLeftMouseUp)];
 BeatClock clock{rate,double(engine.transport.bpm())};
 assert(engine.transport.position()==clock.frame(5760));
 engine.transport.stop();
 [ruler setViewport:Timeline{}];
 size(original.width,original.height);
 [studio refresh];
 puts("PASS: native resizing, pinned mixer, selection, automation, editors and ruler hit tests");
}
