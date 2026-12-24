// Included after the desktop controls. All edits and drawing run on AppKit's main thread.
static NSString *noteName(unsigned key){
 static NSArray *names=@[@"C",@"C♯",@"D",@"D♯",@"E",@"F",@"F♯",@"G",@"G♯",@"A",@"A♯",@"B"];
 return [NSString stringWithFormat:@"%@%d",names[key%12],int(key/12)-1];
}

@interface SliceEditor : Canvas {
 uint64_t trackID;
 unsigned drag,litMask;
 Playhead *line;
 NSBezierPath *waveform;
 int displayedKey;
 SliceMap draft;
 WaveView view;
 unsigned focused;
 NSSegmentedControl *zoom;
 CGFloat cachedScale,cachedWidth;
 NSSlider *amplitude;
 NSTextField *heading,*hint;
 NSPopUpButton *first;
 NSButton *undo,*useKey,*chokeButton;
}
-(void)bindSelection;
-(void)tick;
@end
static SliceEditor *editorPanel;
@implementation SliceEditor
-(Track*)track{
 auto t=engine.current();
 return t&&t->sampler&&t->port.id==trackID?t:nullptr;
}
-(CGFloat)span{return NSWidth(self.bounds)-32;}
-(double)xForEdge:(double)e{
 auto t=[self track];
 return 16+[self span]*view.fraction(std::round(e*t->length()));
}
-(void)scale:(id)sender{waveform=nil;self.needsDisplay=YES;}
-(void)zoom:(id)sender{
 auto t=[self track];if(!t)return;
 unsigned a=t->slices.boundary(focused,t->length());
 unsigned b=t->slices.boundary(focused+1,t->length());
 view={0,t->length()};
 if(zoom.selectedSegment==1)view={a,b-a};
 if(zoom.selectedSegment==2)view={a,std::min(b-a,800u)};
 [self scale:nil];
}
-(void)zoomAt:(NSEvent*)e factor:(double)factor{
 auto t=[self track];if(!t||drag)return;
 auto p=[self convertPoint:e.locationInWindow fromView:nil];
 view=view.zoom((p.x-16)/[self span],factor,t->length());
 zoom.selectedSegment=-1;[self scale:nil];
}
-(void)magnifyWithEvent:(NSEvent*)e{[self zoomAt:e factor:exp(-e.magnification)];}
-(void)scrollWheel:(NSEvent*)e{
 auto t=[self track];if(!t||drag)return;
 if(fabs(e.scrollingDeltaX)>fabs(e.scrollingDeltaY)){
  double shift=e.scrollingDeltaX*view.count/[self span];
  view.start=unsigned(std::clamp(round(view.start-shift),0.,double(t->length()-view.count)));
  zoom.selectedSegment=-1;[self scale:nil];
 }else [self zoomAt:e factor:exp(-e.scrollingDeltaY*(e.hasPreciseScrollingDeltas?.01:.18))];
}
-(void)viewDidChangeBackingProperties{[super viewDidChangeBackingProperties];[self scale:nil];}
-(void)bindSelection{
 auto t=engine.current();
 drag=0;
 self.hidden=!t||!t->sampler;
 if(self.hidden){trackID=0;return;}
 if(trackID!=t->port.id){
  view={0,t->length()};focused=0;waveform=nil;
  zoom.selectedSegment=0;
 }
 focused=std::min(focused,t->slices.count-1);
 trackID=t->port.id;
 displayedKey=-2;
 if(!heading){
  line=playhead(self,50,120,white);
  heading=label(self,@"",NSMakeRect(16,15,355,24),15,white);
  chokeButton=[NSButton checkboxWithTitle:@"Choke" target:self action:@selector(toggleChoke:)];
  chokeButton.frame=NSMakeRect(387,13,91,25);
  chokeButton.toolTip=@"Each new chop fades out the previous chop on this sampler only.";
  [self addSubview:chokeButton];
  label(self,@"FIRST KEY",NSMakeRect(490,19,70,16),10,dim);
  first=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(554,10,139,32) pullsDown:NO];
  first.target=self;first.action=@selector(rootChanged:);[self addSubview:first];
  useKey=button(self,@"Use last key",NSMakeRect(697,10,123,32),@selector(lastKey:));
  useKey.target=self;
  undo=button(self,@"Undo",NSMakeRect(820,10,76,32),@selector(undoCut:));undo.target=self;
  label(self,@"DIVIDE",NSMakeRect(16,188,58,20),11,dim);
  int i=0;
  for(int n:{1,4,8,16,32}){
   NSString *text=n==1?@"Reset":[NSString stringWithFormat:@"%d",n];
   NSButton *b=button(self,text,NSMakeRect(68+i*64,180,65,31),@selector(divide:),n);
   b.target=self;++i;
  }
  hint=label(self,@"",NSMakeRect(398,187,485,20),13,mint);
  hint.alignment=NSTextAlignmentRight;
  zoom=[NSSegmentedControl segmentedControlWithLabels:@[@"Full",@"Slice",@"Attack"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(zoom:)];
  zoom.frame=NSMakeRect(16,216,198,28);zoom.selectedSegment=0;[self addSubview:zoom];
  amplitude=[NSSlider sliderWithValue:1 minValue:.25 maxValue:4 target:self action:@selector(scale:)];
  amplitude.frame=NSMakeRect(225,218,90,24);amplitude.toolTip=@"Waveform gain (display only)";
  [self addSubview:amplitude];
  label(self,@"Click to hear  ·  Option-click to split  ·  Drag to move  ·  Right-click to merge",NSMakeRect(331,222,557,22),12,dim);
 }
 heading.stringValue=[NSString stringWithFormat:@"SAMPLER    /    %u chops    ·    %.2f s    /    %@",t->slices.count,t->length()/rate,engine.project.tracks[engine.selected()][@"name"]];
 chokeButton.state=t->sampler->choke.load()?NSControlStateValueOn:NSControlStateValueOff;
 [first removeAllItems];
 for(unsigned k=0;k+t->slices.count<=128;k++)
  [first addItemWithTitle:[NSString stringWithFormat:@"%@   ·   %u",noteName(k),k]];
 [first selectItemAtIndex:t->slices.root];undo.enabled=!t->history.empty();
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
 hint.stringValue=[NSString stringWithFormat:@"Play %@–%@   ·   MIDI %u–%u%@",noteName(m.root),noteName(m.root+m.count-1),m.root,m.root+m.count-1,last];
}
-(void)updateCursor:(id)sender{
 auto t=[self track];if(!t||self.hidden)return;
 unsigned mask=t->sampler->activeMask.load();
 if(mask!=litMask){litMask=mask;self.needsDisplay=YES;}
 if(!mask&&!t->playing){moveLine(line,-1);return;}
 double pos=mask?t->sampler->cursor.load():fmod(displayedFrame(),t->length());
 double f=view.fraction(pos);
 moveLine(line,f<0||f>=1?-1:16+[self span]*f);
}
-(void)commit:(const SliceMap&)map{
 auto t=[self track];if(!t)return;
 auto before=t->slices;
 if(!t->edit(map)){
  activity.stringValue=@"Choose a lower first key or leave more space between cuts.";NSBeep();[self bindSelection];return;
 }
 if(t->history.size()>=64)t->history.erase(t->history.begin());
 t->history.push_back(before);
 changed([NSString stringWithFormat:@"Sampler   /   %u chops mapped from %@",map.count,noteName(map.root)]);
 [self bindSelection];
}
-(void)undoCut:(id)sender{
 auto t=[self track];if(!t||t->history.empty())return;
 t->edit(t->history.back());t->history.pop_back();
 changed(@"Undid sampler edit");[self bindSelection];
}
-(void)toggleChoke:(NSButton*)sender{
 auto t=[self track];if(!t)return;
 const bool enabled=sender.state==NSControlStateValueOn;
 t->sampler->choke=enabled;
 changed(enabled?@"Choke on   /   One chop at a time on this sampler":@"Choke off   /   Chops can overlap on this sampler");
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
 if(!m.divide(unsigned(sender.tag))){activity.stringValue=@"Lower the first key to fit all chops.";return;}
 [self commit:m];
}
-(void)drawRect:(NSRect)rect{
 auto t=[self track];if(!t)return;
 const auto &m=drag?draft:t->slices;
 unsigned active=t->sampler->activeMask.load();
 const CGFloat width=[self span],scale=std::max(1.,self.window.backingScaleFactor);
 if(!waveform||scale!=cachedScale||width!=cachedWidth){
  cachedScale=scale;cachedWidth=width;
  waveform=stereoPath(t->sample,view,NSMakeRect(16,52,width,96),scale,amplitude.doubleValue);
 }
 [NSGraphicsContext saveGraphicsState];NSRectClip(NSMakeRect(16,50,width,120));
 for(unsigned i=0;i<m.count;i++){
  CGFloat x=std::max(16.,[self xForEdge:m.edge[i]]);
  CGFloat w=std::min(16+width,[self xForEdge:m.edge[i+1]])-x;
  if(w<=0)continue;
  bool lit=active&(1u<<i);
  [ink(lit?0x56594f:(i==focused?0x393c35:0x252821))setFill];
  NSRectFill(NSMakeRect(x,50,w,120));
  if(w>20){
   NSString *key=noteName(m.root+i);
   [key drawInRect:NSMakeRect(x+3,148,w-3,17) withAttributes:@{NSFontAttributeName:[NSFont monospacedSystemFontOfSize:w>34?11:9 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(lit?white:dim)}];
  }
 }
 [ink(0x53564d)setFill];
 for(int y:{76,124})NSRectFill(NSMakeRect(16,y,width,1/scale));
 [ink(0xedece1)setStroke];[waveform stroke];
 for(unsigned i=1;i<m.count;i++){
  CGFloat x=[self xForEdge:m.edge[i]];
  [ink(i==drag?white:0xaaa99f)setFill];NSRectFill(NSMakeRect(x,50,1,120));
  NSRectFill(NSMakeRect(x-3,50,7,6));
 }
 [NSGraphicsContext restoreGraphicsState];
}
-(double)point:(NSEvent*)e{
 NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
 if(!drag&&(p.y<50||p.y>170||p.x<16||p.x>16+[self span]))return -1;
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
  else activity.stringValue=@"Cannot split here. Check the first key and 32-chop limit.";
  return;
 }
 drag=[self marker:x];
 if(!drag){
  focused=draft.slice(x);self.needsDisplay=YES;
  if(e.clickCount==2){zoom.selectedSegment=1;[self zoom:nil];}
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
