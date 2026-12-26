// Included after the desktop controls. All edits and drawing run on AppKit's main thread.
static NSString *noteName(unsigned key){
 static NSArray *names=@[@"C",@"C♯",@"D",@"D♯",@"E",@"F",@"F♯",@"G",@"G♯",@"A",@"A♯",@"B"];
 return [NSString stringWithFormat:@"%@%d",names[key%12],int(key/12)-1];
}

static bool commitSampler(unsigned i,NSDictionary *values,HistoryEdit edit);
static NSDictionary *replayEdit(bool redo,NSString *kind=nil,NSString *client=nil);

@interface SliceEditor : Canvas {
 uint64_t trackID;
 unsigned drag,litMask;
 Playhead *line;
 StereoTrace *waveform;
 int displayedKey;
 SliceMap draft;
 WaveView view;
 unsigned focused;
 NSInteger zoomMode;
 RelayButton *zoomKeys[3];
 CGFloat cachedScale,cachedWidth;
 NSSlider *amplitude;
 NSTextField *heading,*hint;
 NSPopUpButton *first;
 NSButton *undo,*useKey,*chokeButton;
}
-(void)prepareControls;
-(void)bindSelection;
-(void)tick;
-(void)syncUndo;
@end
static SliceEditor *editorPanel;
static void updateSamplerUndo(){[editorPanel syncUndo];}
@implementation SliceEditor
-(Track*)track{
 auto t=engine.current();
 return t&&t->sampler&&!t->audioLane&&t->port.id==trackID?t:nullptr;
}
-(CGFloat)span{return NSWidth(self.bounds)-32;}
-(double)xForEdge:(double)e{
 auto t=[self track];
 return 16+[self span]*view.fraction(std::round(e*t->length()));
}
-(void)scale:(id)sender{waveform=nil;displayedKey=-2;self.needsDisplay=YES;}
-(void)showZoom:(NSInteger)mode{
 zoomMode=mode;
 for(int i=0;i<3;i++){
  zoomKeys[i].state=i==mode;
  zoomKeys[i].needsDisplay=YES;
 }
}
-(WaveView)framesForZoom:(NSInteger)mode{
 auto t=[self track];if(!t)return {};
 unsigned a=t->slices.boundary(focused,t->length());
 unsigned b=t->slices.boundary(focused+1,t->length());
 if(mode==1)return {a,b-a};
 if(mode==2)return {a,std::min(b-a,800u)};
 return {0,t->length()};
}
-(void)zoom:(NSButton*)sender{
 if(sender)[self showZoom:sender.tag];
 view=[self framesForZoom:zoomMode];[self scale:nil];
}
-(WaveView)visibleFrames{return view;}
-(void)showFrames:(WaveView)frames{
 view=frames;[self showZoom:-1];[self scale:nil];
}
-(void)zoomAt:(NSEvent*)e factor:(double)factor{
 auto t=[self track];if(!t||drag)return;
 auto p=[self convertPoint:e.locationInWindow fromView:nil];
 [self showFrames:view.zoom((p.x-16)/[self span],factor,t->length())];
}
-(void)magnifyWithEvent:(NSEvent*)e{[self zoomAt:e factor:exp(-e.magnification)];}
-(void)scrollWheel:(NSEvent*)e{
 auto t=[self track];if(!t||drag)return;
 if(fabs(e.scrollingDeltaX)>fabs(e.scrollingDeltaY)){
  double shift=e.scrollingDeltaX*view.count/[self span];
  view.start=unsigned(std::clamp(round(view.start-shift),0.,double(t->length()-view.count)));
  [self showZoom:-1];[self scale:nil];
 }else [self zoomAt:e factor:exp(-e.scrollingDeltaY*(e.hasPreciseScrollingDeltas?.01:.18))];
}
-(void)viewDidChangeBackingProperties{[super viewDidChangeBackingProperties];[self scale:nil];}
-(void)updateKeyCount:(NSInteger)keys{
 while(first.numberOfItems>keys)[first removeItemAtIndex:first.numberOfItems-1];
 for(unsigned k=unsigned(first.numberOfItems);k<keys;k++)
  [first addItemWithTitle:[NSString stringWithFormat:@"%@   ·   %u",noteName(k),k]];
}
// Build the reusable controls independently of the selected track. The first
// project can bind its sampler without constructing a menu and view hierarchy.
-(void)prepareControls{
 if(heading)return;
 line=playhead(self,50,155,RelayStyle::Accent);
 heading=label(self,@"",NSMakeRect(16,15,311,24),15,Layout::graphite);heading.font=RelayStyle::plex(14);
 chokeButton=toggleKey(self,@"Choke",NSMakeRect(334,11,78,29),@selector(toggleChoke:));
 chokeButton.toolTip=@"Each new chop fades out the previous chop on this sampler only.";

 label(self,@"FIRST KEY",NSMakeRect(420,19,70,16),10,Layout::muted).autoresizingMask=NSViewMinXMargin;
 first=[[SelectorKey alloc]initWithFrame:NSMakeRect(487,10,139,32) pullsDown:NO];
 first.target=self;first.action=@selector(rootChanged:);[self addSubview:first];
 useKey=cap(self,@"Use last key",NSMakeRect(625,10,123,32),@selector(lastKey:));
 useKey.target=self;
 undo=cap(self,@"Undo",NSMakeRect(748,10,76,32),@selector(undoCut:));undo.target=self;
 heading.autoresizingMask=NSViewWidthSizable;
 chokeButton.autoresizingMask=first.autoresizingMask=useKey.autoresizingMask=undo.autoresizingMask=NSViewMinXMargin;
 label(self,@"DIVIDE",NSMakeRect(16,223,58,20),11,Layout::muted);
 int i=0;
 for(int n:{1,4,8,16,32}){
  NSString *text=n==1?@"Reset":[NSString stringWithFormat:@"%d",n];
  NSButton *b=cap(self,text,NSMakeRect(68+i*64,215,65,31),@selector(divide:),n);
  b.target=self;++i;
 }
 hint=label(self,@"",NSMakeRect(398,222,645,20),13,Layout::muted);
 hint.alignment=NSTextAlignmentRight;hint.autoresizingMask=NSViewWidthSizable;
 NSArray *modes=@[@"Full",@"Slice",@"Attack"];
 for(int i=0;i<3;i++){
  zoomKeys[i]=keyFace(self,RelayKey::Mode,modes[i],NSMakeRect(855+63*i,10,61,30),@selector(zoom:),i);
  zoomKeys[i].target=self;zoomKeys[i].autoresizingMask=NSViewMinXMargin;
 }
 [self showZoom:0];
 amplitude=[RelayFader sliderWithValue:1 minValue:.25 maxValue:4 target:self action:@selector(scale:)];
 amplitude.frame=NSMakeRect(116,251,115,24);amplitude.toolTip=@"Waveform gain (display only)";
 [self addSubview:amplitude];
 label(self,@"DISPLAY GAIN",NSMakeRect(16,258,96,18),10,Layout::muted);
 label(self,@"Double-click to zoom  ·  Scroll to zoom or pan  ·  Option-click to split  ·  Drag to move  ·  Right-click to merge",NSMakeRect(261,255,775,22),12,Layout::muted).autoresizingMask=NSViewWidthSizable;
 [self updateKeyCount:128];
}
-(void)bindSelection{
 cancelMotion(self);
 auto t=engine.current();
 drag=0;
 self.hidden=!t||!t->sampler||t->audioLane;
 if(self.hidden){trackID=0;return;}
 if(trackID!=t->port.id){
  view={0,t->length()};focused=0;waveform=nil;
  [self showZoom:0];
 }
 focused=std::min(focused,t->slices.count-1);
 trackID=t->port.id;
 displayedKey=-2;
 [self prepareControls];
 if(zoomMode>0)[self zoom:nil];
 heading.stringValue=[NSString stringWithFormat:@"%@   ·   %.2f s",engine.project.tracks[engine.selected()][@"name"],t->length()/rate];
 chokeButton.state=t->sampler->choke.load()?NSControlStateValueOn:NSControlStateValueOff;
 [self updateKeyCount:129-t->slices.count];
 [first selectItemAtIndex:t->slices.root];[self syncUndo];
 self.needsDisplay=YES;[self tick];
}
-(void)tick{
 auto t=[self track];if(!t)return;
 auto &m=t->slices;
 int key=t->sampler->lastKey.load();
 if(key==displayedKey)return;
 displayedKey=key;
 useKey.enabled=key>=0;
 NSString *last=key<0?@"":[NSString stringWithFormat:@"    /    Last key %@ (%d)",noteName(key),key];
 hint.stringValue=[NSString stringWithFormat:@"Slice %u / %u    ·    %@    ·    %.2f ms    ·    Stereo %.1f kHz%@",focused+1,m.count,noteName(m.root+focused),view.count*1000./rate,rate/1000.,last];
}
-(void)showFrame:(double)frame{
 auto t=[self track];if(!t||self.hidden)return;
 unsigned mask=t->sampler->activeMask.load();
 if(mask!=litMask){litMask=mask;self.needsDisplay=YES;}
 if(!mask&&!t->playing){moveLine(line,-1);return;}
 double pos=mask?t->sampler->cursor.load():fmod(frame,t->length());
 double f=view.fraction(pos);
 moveLine(line,f<0||f>=1?-1:16+[self span]*f);
}
-(void)commit:(const SliceMap&)map{
 auto t=[self track];if(!t)return;
 if(!map.valid(t->length())||!commitSampler(engine.selected(),Engine::samplerFields(&map,nil),{})){
  showIssue(@"Choose a lower first key or leave more space between cuts.");NSBeep();[self bindSelection];return;
 }
 [self bindSelection];
}
-(void)syncUndo{
 auto action=history.undo.lastObject;
 undo.enabled=[action.kind isEqual:@"sampler"]&&[action.patch[@"track"] isEqual:engine.project.selected];
}
-(void)undoCut:(id)sender{
 [self syncUndo];if(!undo.enabled)return;
 @try{replayEdit(false,@"sampler");}
 @catch(NSException *e){showIssue(e.reason);NSBeep();}
}
-(void)toggleChoke:(NSButton*)sender{
 if(![self track])return;
 commitSampler(engine.selected(),@{@"choke":@(sender.state==NSControlStateValueOn)},{});
}
-(void)rootChanged:(id)sender{
 auto t=[self track];if(!t)return;
 auto m=t->slices;m.root=unsigned(first.indexOfSelectedItem);[self commit:m];
}
-(void)lastKey:(id)sender{
 auto t=[self track];if(!t)return;
 auto m=t->slices;m.root=unsigned(t->sampler->lastKey.load());[self commit:m];
}
-(void)divide:(NSButton*)sender{
 auto t=[self track];if(!t)return;
 auto m=t->slices;
 if(!m.divide(unsigned(sender.tag))){showIssue(@"Lower the first key to fit all chops.");return;}
 [self commit:m];
}
-(void)drawRect:(NSRect)rect{
 auto t=[self track];if(!t)return;
 const auto &m=drag?draft:t->slices;
 unsigned active=t->sampler->activeMask.load();
 const CGFloat width=[self span],scale=std::max(1.,self.window.backingScaleFactor);
 if(!waveform||scale!=cachedScale||width!=cachedWidth){
  cachedScale=scale;cachedWidth=width;
  waveform=stereoPath(t->sample,view,NSMakeRect(16,71,width,110),scale,amplitude.doubleValue);
 }
 [NSGraphicsContext saveGraphicsState];NSRectClip(NSMakeRect(16,50,width,155));
 for(unsigned i=0;i<m.count;i++){
  CGFloat x=std::max(16.,[self xForEdge:m.edge[i]]);
  CGFloat w=std::min(16+width,[self xForEdge:m.edge[i+1]])-x;
  if(w<=0)continue;
  bool lit=active&(1u<<i);
  [ink(lit?RelayStyle::Rail:(i==focused?RelayStyle::Slice:RelayStyle::CanvasFill))setFill];
  NSRectFill(NSMakeRect(x,50,w,155));
  if(w>20){
   Layout::type([NSString stringWithFormat:@"%02u",i+1],x+5,54,Layout::muted);
   NSString *key=noteName(m.root+i);
   [key drawInRect:NSMakeRect(x+3,184,w-3,17) withAttributes:@{NSFontAttributeName:[NSFont monospacedSystemFontOfSize:w>34?11:9 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(i==focused?white:dim)}];
  }
 }
 [waveform drawWithColor:ink(Layout::graphite)];
 for(unsigned i=1;i<m.count;i++){
  CGFloat x=[self xForEdge:m.edge[i]];
  [ink(i==drag?white:RelayStyle::Rail)setFill];NSRectFill(NSMakeRect(x,50,1,155));
  auto marker=[NSBezierPath bezierPath];
  [marker moveToPoint:NSMakePoint(x,50)];[marker lineToPoint:NSMakePoint(x+6,50)];
  [marker lineToPoint:NSMakePoint(x,56)];[marker fill];
 }
 [NSGraphicsContext restoreGraphicsState];
}
-(double)point:(NSEvent*)e{
 NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
 if(!drag&&(p.y<50||p.y>205||p.x<16||p.x>16+[self span]))return -1;
 return view.frame(std::clamp((p.x-16)/[self span],0.,1.))/[self track]->length();
}
-(unsigned)marker:(double)x{
 auto t=[self track];if(!t)return 0;
 double d=6.*view.count/([self span]*t->length());unsigned found=0;
 for(unsigned i=1;i<t->slices.count;i++){
  double delta=fabs(t->slices.edge[i]-x);
  if(delta<d){found=i;d=delta;}
 }
 return found;
}
-(void)mouseDown:(NSEvent*)e{
 auto t=[self track];if(!t)return;
 double x=[self point:e];if(x<0)return;
 draft=t->slices;
 if(e.modifierFlags&NSEventModifierFlagOption){
  if(draft.split(x))[self commit:draft];
  else showIssue(@"Cannot split here. Check the first key and 32-chop limit.");
  return;
 }
 drag=[self marker:x];
 if(!drag){
  focused=draft.slice(x);displayedKey=-2;self.needsDisplay=YES;
  if(e.clickCount==2){[self showZoom:1];[self zoom:nil];}
  else t->sampler->preview(focused);
 }
}
-(void)mouseDragged:(NSEvent*)e{
 auto t=[self track];if(!drag||!t)return;
 double x=[self point:e];
 if(x>draft.edge[drag-1]&&x<draft.edge[drag+1])draft.edge[drag]=x;
 self.needsDisplay=YES;
}
-(void)mouseUp:(NSEvent*)e{
 if(!drag)return;
 auto t=[self track];auto i=drag;drag=0;
 if(t&&draft.edge[i]!=t->slices.edge[i])[self commit:draft];
}
-(void)rightMouseDown:(NSEvent*)e{
 auto t=[self track];if(!t)return;
 auto m=t->slices;
 if(m.erase([self marker:[self point:e]]))[self commit:m];
}
@end
