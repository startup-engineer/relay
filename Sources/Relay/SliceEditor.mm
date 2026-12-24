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
-(void)bindSelection{
 auto t=engine.current();
 drag=0;
 self.hidden=!t||!t->sampler;
 if(self.hidden){trackID=0;return;}
 if(trackID!=t->port.id)waveform=waveformPath(*t,NSMakeRect(16,57,872,82),872,0);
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
  label(self,@"Click to audition     •     Option-click to split     •     Drag a line to move it     •     Right-click a line to remove it",NSMakeRect(16,221,872,22),13,dim);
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
 moveLine(line,16+872*pos/t->length());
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
 const CGFloat width=872;
 for(unsigned i=0;i<m.count;i++){
  CGFloat x=16+width*m.edge[i],w=width*(m.edge[i+1]-m.edge[i]);
  bool lit=active&(1u<<i);
  [ink(lit?0x276e5e:(i%2?0x1d2931:0x141b22))setFill];
  NSRectFill(NSMakeRect(x,50,w,120));
  if(w>20){
   NSString *key=noteName(m.root+i);
   [key drawInRect:NSMakeRect(x+3,148,w-3,17) withAttributes:@{NSFontAttributeName:[NSFont monospacedSystemFontOfSize:w>34?11:9 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(lit?white:dim)}];
  }
 }
 [ink(mint)setFill];
 [waveform fill];
 for(unsigned i=1;i<m.count;i++){
  CGFloat x=16+width*m.edge[i];
  [ink(i==drag?white:0xf5bd7c)setFill];NSRectFill(NSMakeRect(x,50,1,120));
  NSRectFill(NSMakeRect(x-3,50,7,6));
 }

}
-(double)point:(NSEvent*)e{
 NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
 if(!drag&&(p.y<50||p.y>170||p.x<16||p.x>888))return -1;
 return std::clamp((p.x-16)/872.,0.,1.);
}
-(unsigned)marker:(double)x{
 auto t=[self track];if(!t)return 0;
 double d=6./872;unsigned found=0;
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
 if(!drag)t->sampler->preview(draft.slice(x));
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
