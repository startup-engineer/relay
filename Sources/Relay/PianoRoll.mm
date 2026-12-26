// One bar per page. Never retain a render object across AppKit events.
namespace Roll {
constexpr int x=116,y=54,w=928,h=12,rows=16,bar=BeatClock::bar;
inline int fit(NSArray *notes,int fallback){
 if(!notes.count)return fallback;
 int low=127,high=0;
 for(NSDictionary *note in notes){
  int key=[note[@"key"] intValue];low=std::min(low,key);high=std::max(high,key);
 }
 if(high-low>=rows)return std::min(low,128-rows);
 return std::clamp(low-(rows-1-(high-low))/2,0,128-rows);
}
inline unsigned grid(NSInteger index){return 480u>>index;}
inline int column(double px,double span=w){return int(std::floor((px-x)*bar/span));}
inline int row(double py){return rows-1-int(std::floor((py-y)/h));}
inline CGFloat pixel(double tick,double span=w){return x+tick*span/bar;}
inline void fill(NSRect rect,unsigned color){[ink(color)setFill];NSRectFill(rect);}
inline void text(NSString *value,int left,int top,unsigned color){
 [value drawAtPoint:NSMakePoint(left,top) withAttributes:@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(color)}];
}
}
@interface PianoRoll:Canvas {
 uint64_t token;
 Playhead *line;
 CFTimeInterval intervalStart;
 unsigned refreshCount,lastRoot,lastSlices;
 int low,page,selection,anchor,grab;
 BOOL resizing,dragging;
 NSDictionary *lane,*doc,*draft;
 NSUInteger placementIndex;
 NSTextField *heading,*timeLabel,*pageLabel,*velocityLabel,*hint;
 NSPopUpButton *tempo,*bars,*snap;
 NSButton *enabled,*follow;
 NSSlider *velocity;
}
@property(nonatomic) double refreshHz;
-(void)bind;
-(NSDictionary*)boundPlacement;
-(BOOL)hasEditableNote;
-(void)tick;
@end
static PianoRoll *roll;
static RelayButton *editorSwitch,*samplerTab;
static void prepareWarpTempo(unsigned bpm,NSString *client,MediaCompletion done);
static bool needsWarpTempo(unsigned bpm){
 if(bpm==engine.project.bpm)return false;
 for(NSDictionary *row in engine.project.tracks)
  for(NSDictionary *region in row[@"regions"])if(region[@"warp"])return true;
 return false;
}
static void changeTempo(unsigned bpm,HistoryEdit edit={}){
 unsigned previous=engine.transport.bpm();
 if(previous==bpm)return;
 require(!isRecording(),@"Finish recording before changing tempo");
 if(needsWarpTempo(bpm)){
  prepareWarpTempo(bpm,edit.client,^(NSException *error){
   if(error){[roll bind];showIssue(error.reason);}
  });
  return;
 }
 engine.setBpm(bpm);
 rebindLoopTempo();
 [header syncMode];
 [roll bind];
 history.commit(edit,@"tempo",@{@"bpm":@(previous)},@"Tempo updated   /   Audio loops retain their recorded speed",
                [](HistoryEdit e){changeTempo([e.entry[@"bpm"] unsignedIntValue],e);});
}

@implementation PianoRoll
-(CGFloat)span{return NSWidth(self.bounds)-Roll::x-16;}
-(NSButton*)control:(NSString*)title x:(int)x y:(int)y width:(int)w action:(SEL)action {
 auto b=cap(self,title,NSMakeRect(x,y,w,30),action);b.target=self;
 if(action==@selector(page:)||action==@selector(keys:))b.autoresizingMask=NSViewMinXMargin;
 return b;
}
-(NSPopUpButton*)menuAt:(int)x width:(int)w action:(SEL)action {
 auto m=[[SelectorKey alloc]initWithFrame:NSMakeRect(x,5,w,28) pullsDown:NO];
 m.target=self;m.action=action;[self addSubview:m];return m;
}
-(NSButton*)check:(NSString*)title at:(int)x{
 return toggleKey(self,title,NSMakeRect(x,5,84,28),@selector(options:));
}
-(instancetype)initWithFrame:(NSRect)frame {
 if(!(self=[super initWithFrame:frame]))return nil;
 self.wantsLayer=YES;

 line=playhead(self,Roll::y-5,Roll::h*Roll::rows+5,RelayStyle::Accent);
 heading=label(self,@"",NSMakeRect(16,10,145,21),14,white);heading.font=RelayStyle::plex(13);
 timeLabel=label(self,@"",NSMakeRect(902,258,148,21),12,dim);
 tempo=[self menuAt:166 width:103 action:@selector(tempo:)];
 for(int i=30;i<=300;i++)[tempo addItemWithTitle:[NSString stringWithFormat:@"%d BPM",i]];
 tempo.toolTip=@"Changing tempo stops and rewinds. Audio loops keep their original speed.";
 bars=[self menuAt:273 width:88 action:@selector(options:)];
 for(int i=1;i<=16;i++)[bars addItemWithTitle:[NSString stringWithFormat:@"%d bar%@",i,i==1?@"":@"s"]];
 snap=[self menuAt:365 width:112 action:@selector(redraw:)];
 [snap addItemsWithTitles:@[@"Grid  1/8",@"Grid  1/16",@"Grid  1/32"]];[snap selectItemAtIndex:1];
 enabled=[self check:@"Enabled" at:490];
 follow=[self check:@"Follow" at:580];follow.action=@selector(tick:);follow.state=NSControlStateValueOn;
 [self control:@"‹" x:742 y:4 width:44 action:@selector(page:)].tag=-1;
 pageLabel=label(self,@"",NSMakeRect(796,13,91,20),12,white);pageLabel.alignment=NSTextAlignmentCenter;
 [self control:@"›" x:878 y:4 width:44 action:@selector(page:)].tag=1;
 [self control:@"−" x:942 y:4 width:40 action:@selector(keys:)].tag=-12;
 [self control:@"+" x:994 y:4 width:40 action:@selector(keys:)].tag=12;
 velocityLabel=label(self,@"",NSMakeRect(16,258,112,24),13,mint);
 velocity=[RelayFader sliderWithValue:100 minValue:1 maxValue:127 target:self action:@selector(level:)];
 velocity.frame=NSMakeRect(133,252,161,26);velocity.continuous=NO;[self addSubview:velocity];
 [self control:@"Delete note" x:303 y:250 width:120 action:@selector(remove:)];
 hint=label(self,@"",NSMakeRect(439,258,450,24),12,dim);
 pageLabel.autoresizingMask=timeLabel.autoresizingMask=NSViewMinXMargin;
 hint.autoresizingMask=NSViewWidthSizable;
 self.toolTip=@"Click to add, drag to move or resize, right-click to delete. Use − and + to change octaves.";
 return self;
}
-(NSDictionary*)boundPlacement{
 auto v=engine.current();
 return v&&v->port.id==token&&doc[@"id"]?doc:nil;
}
-(void)bind {
 auto v=engine.current();
 uint64_t next=v?v->port.id:0;
 lane=v?midiLaneForTrack(engine.project.tracks[engine.selected()]):nil;
 NSArray *parts=lane[@"placements"];
 NSDictionary *value=lane;
 if(parts){
  placementIndex=0;
  if(v->editingClip){
   NSUInteger idx=[parts indexOfObjectPassingTest:^BOOL(NSDictionary *p,NSUInteger,BOOL*){
    return [p[@"id"] isEqual:v->editingClip];
   }];
   if(idx!=NSNotFound)placementIndex=idx;
  }
  value=parts[placementIndex];v->editingClip=value[@"id"];
 }else if(v)v->editingClip=nil;
 if(next!=token||!((doc[@"id"]==value[@"id"])||[doc[@"id"] isEqual:value[@"id"]])){
  token=next;page=0;doc=nil;
  low=Roll::fit(value[@"notes"],v&&v->sampler?std::min(112u,v->slices.root):48);
 }
 if(!doc||![value isEqual:doc]){
  doc=value?:emptyClip();selection=-1;draft=nil;dragging=NO;
  hint.stringValue=@"";
 }
 heading.stringValue=v?(doc[@"name"]?:engine.project.tracks[engine.selected()][@"name"]):@"Select a track in Relay";
 [tempo selectItemAtIndex:engine.transport.bpm()-30];
 [bars selectItemAtIndex:[doc[@"bars"] intValue]-1];
 enabled.state=[doc[@"enabled"] boolValue];
 page=std::min(page,[doc[@"bars"] intValue]-1);
 self.needsDisplay=YES;[self tick];
}
-(void)tick:(id)sender{[self tick];}
-(void)redraw:(id)sender{self.needsDisplay=YES;}
-(void)showTick:(double)pos atTime:(double)now{
 if(!intervalStart||now-intervalStart>2){intervalStart=now;refreshCount=0;self.refreshHz=0;}
 ++refreshCount;
 if(now-intervalStart>=1){
  self.refreshHz=refreshCount/(now-intervalStart);intervalStart=now;refreshCount=0;
 }
 if(!token){moveLine(line,-1);return;}
 auto v=engine.current();
 if(!v||token!=v->port.id){moveLine(line,-1);return;}
 if(v->sampler&&(lastRoot!=v->slices.root||lastSlices!=v->slices.count)){
  lastRoot=v->slices.root;lastSlices=v->slices.count;self.needsDisplay=YES;
 }
 int count=[doc[@"bars"] intValue];
 pos-=[doc[@"startTick"] doubleValue];
 if(pos<0||pos>=midiDurationTicks(doc)){moveLine(line,-1);return;}
 pos=fmod(pos,count*Roll::bar);
 if(follow.state&&engine.transport.running()&&!dragging){
  int next=std::min(int(pos/Roll::bar),count-1);
  if(page!=next){page=next;self.needsDisplay=YES;}
 }
 pos-=page*Roll::bar;
 moveLine(line,pos>=0&&pos<Roll::bar?Roll::pixel(pos,self.span):-1);
}
-(void)tick{[self showPosition:BeatClock{rate,double(engine.transport.bpm())}.position(uint64_t(displayedFrame()))];}
-(void)showPosition:(BeatClock::Position)p{
 updateLabel(timeLabel,[NSString stringWithFormat:@"%@  %llu . %u . %03u",engine.transport.running()?@"▶":engine.transport.mode()==Transport::Mode::Paused?@"Ⅱ":@"■",p.bar,p.beat,p.tick]);
 updateLabel(pageLabel,[NSString stringWithFormat:@"Bar %d / %@",page+1,doc[@"bars"]]);
 updateLabel(velocityLabel,[NSString stringWithFormat:@"Velocity   %d",velocity.intValue]);
}
-(void)tempo:(id)sender{
 @try{changeTempo(unsigned(tempo.indexOfSelectedItem)+30);}
 @catch(NSException *e){[self bind];showIssue(e.reason);}
}
-(void)commit:(NSDictionary*)value index:(int)index {
 auto v=engine.current();if(!v||v->port.id!=token){[self bind];return;}
 @try{
  unsigned i=unsigned(engine.selected());
  NSDictionary *next=value;
  if(lane[@"placements"]){
   NSMutableArray *parts=[lane[@"placements"] mutableCopy];
   parts[placementIndex]=value;
   uint64_t end=[value[@"startTick"] unsignedLongLongValue]+midiDurationTicks(value);
   next=@{@"placements":parts,@"enabled":lane[@"enabled"],@"loop":@NO,
          @"bars":@(std::max<uint64_t>([lane[@"bars"] unsignedIntValue],(end+Roll::bar-1)/Roll::bar))};
  }
  else if(hasMidi(value)){
   next=midiLane(value,engine.project.tracks[i][@"name"]);
   value=next[@"placements"][0];
  }
  commitMidi(i,next,value[@"id"]);
  doc=value;selection=index;hint.stringValue=@"";
 }@catch(NSException *e){hint.stringValue=e.reason;NSBeep();}
 [self bind];
}
-(void)options:(id)sender {
 NSMutableDictionary *m=[doc mutableCopy];m[@"bars"]=@(bars.indexOfSelectedItem+1);
 m[@"enabled"]=@(enabled.state==NSControlStateValueOn);
 [self commit:[m copy] index:selection];
}
-(void)page:(NSButton*)b{
 follow.state=NSControlStateValueOff;page=std::clamp(page+int(b.tag),0,[doc[@"bars"] intValue]-1);self.needsDisplay=YES;[self tick];
}
-(void)keys:(NSButton*)b{low=std::clamp(low+int(b.tag),0,112);self.needsDisplay=YES;[self tick];}
-(void)writeNote:(NSDictionary*)note {
 NSMutableDictionary *m=[doc mutableCopy];NSMutableArray *notes=[m[@"notes"] mutableCopy];
 int i=selection;
 if(i<0){if(!note)return;i=int(notes.count);[notes addObject:note];}
 else if(note)notes[i]=note;
 else [notes removeObjectAtIndex:i];
 m[@"notes"]=[notes copy];[self commit:[m copy] index:note?i:-1];
}
-(void)level:(id)sender {
 if(selection<0)return;
 NSMutableDictionary *n=[doc[@"notes"][selection] mutableCopy];n[@"velocity"]=@(velocity.intValue);[self writeNote:[n copy]];
}
-(BOOL)hasEditableNote{
 return !self.hidden&&!dragging&&[self boundPlacement]&&selection>=0&&selection<[doc[@"notes"] count];
}
-(void)remove:(id)sender{[self writeNote:nil];}
-(int)hit:(NSPoint)p {
 int key=low+Roll::row(p.y),tick=page*Roll::bar+Roll::column(p.x,self.span),i=0;
 for(NSDictionary *n in doc[@"notes"]){
  int delta=tick-[n[@"tick"] intValue];
  if(key==[n[@"key"] intValue]&&delta>=0&&delta<[n[@"duration"] intValue])return i;
  ++i;
 }
 return -1;
}
-(BOOL)inside:(NSPoint)p{
 return token&&NSPointInRect(p,NSMakeRect(Roll::x,Roll::y,self.span,Roll::rows*Roll::h));
}
-(void)rightMouseDown:(NSEvent*)e{
 auto p=[self convertPoint:e.locationInWindow fromView:nil];if(![self inside:p])return;
 selection=[self hit:p];[self remove:nil];
}
-(void)mouseDown:(NSEvent*)e{
 auto p=[self convertPoint:e.locationInWindow fromView:nil];if(![self inside:p])return;
 clearRange();focusEdit(EditFocus::Note,engine.selected());
 selection=[self hit:p];anchor=page*Roll::bar+Roll::column(p.x,self.span);
 int key=low+Roll::row(p.y);
 if(selection<0){
  auto v=engine.current();
  if(v&&v->sampler&&unsigned(key)-v->slices.root>=v->slices.count){
   hint.stringValue=@"This key has no slice. Use a labeled row.";return;
  }
  int step=Roll::grid(snap.indexOfSelectedItem);
  [self writeNote:@{@"tick":@(anchor/step*step),@"duration":@(step),@"key":@(key),@"velocity":@(velocity.intValue)}];
  return;
 }
 NSDictionary *n=doc[@"notes"][selection];velocity.intValue=[n[@"velocity"] intValue];
 grab=anchor-[n[@"tick"] intValue];resizing=[n[@"duration"] intValue]-grab<=35;
 dragging=YES;self.needsDisplay=YES;[self tick];
}
-(void)mouseDragged:(NSEvent*)e{
 if(!dragging||selection<0)return;
 auto p=[self convertPoint:e.locationInWindow fromView:nil];
 NSMutableDictionary *n=[doc[@"notes"][selection] mutableCopy];
 int tick=page*Roll::bar+Roll::column(p.x,self.span),step=Roll::grid(snap.indexOfSelectedItem);
 int end=[doc[@"bars"] intValue]*Roll::bar,start=[n[@"tick"] intValue];
 if(resizing)n[@"duration"]=@(std::clamp(int(BeatClock::snap(std::max(0,tick-start),step)),1,end-start));
 else{
  int key=std::clamp(low+Roll::row(p.y),0,127);
  auto v=engine.current();
  if(v&&v->sampler&&unsigned(key)-v->slices.root>=v->slices.count)return;
  n[@"key"]=@(key);
  n[@"tick"]=@(std::min(end-[n[@"duration"] intValue],int(BeatClock::snap(std::max(0,tick-grab),step))));
 }
 draft=[n copy];self.needsDisplay=YES;
}
-(void)mouseUp:(NSEvent*)e{
 dragging=NO;if(draft){auto value=draft;draft=nil;[self writeNote:value];}
}
-(void)drawRect:(NSRect)rect {
 using namespace Roll;
 CGFloat w=self.span;
 fill(self.bounds,bg);
 if(!token)return;
 auto v=engine.current();if(!v||v->port.id!=token)return;
 for(int i=0;i<rows;i++){
  int k=low+i,top=y+(rows-1-i)*h;
  unsigned slice=unsigned(k)-v->slices.root;
  bool mapped=!v->sampler||slice<v->slices.count;
  bool black=(0x54a>>(k%12))&1;
  fill(NSMakeRect(18,top,x-21,h-1),mapped?(black?RelayStyle::Selected:RelayStyle::CanvasFill):RelayStyle::Rule);
  text(noteName(k),26,top-1,mapped?white:dim);
  if(v->sampler&&mapped)text([NSString stringWithFormat:@"Cut %02u",slice+1],65,top-1,mint);
  for(int b=0;b<4;b++)fill(NSMakeRect(x+b*w/4,top,w/4,h-1),
    !mapped?RelayStyle::Rule:(black?RelayStyle::Selected:RelayStyle::CanvasFill));
 }
 int step=grid(snap.indexOfSelectedItem);
 for(int t=0;t<bar;t+=step){
  bool major=t%BeatClock::ppq==0;
  fill(NSMakeRect(pixel(t,w),y,1,h*rows),major?RelayStyle::Rail:RelayStyle::Rule);
  if(major)text([NSString stringWithFormat:@"%d.%d",page+1,1+t/960],pixel(t,w)+3,y-16,white);
 }
 text(@"KEY",26,y-16,dim);
 int i=0;
 for(NSDictionary *item in doc[@"notes"]){
  BOOL selected=i++==selection;
  auto n=selected&&draft?draft:item;
  int k=[n[@"key"] intValue]-low,t=[n[@"tick"] intValue]-page*bar;
  int end=t+[n[@"duration"] intValue];
  if(k<0||k>=rows||t>=bar||end<=0)continue;
  CGFloat left=pixel(std::max(0,t),w),width=std::max(2.,pixel(std::min(bar,end),w)-left-1);
  int top=y+(rows-1-k)*h;
  [ink(selected?RelayStyle::Accent:enabled.state?mint:dim)setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left,top+1,width,h-3) xRadius:1 yRadius:1]fill];
  if(selected)fill(NSMakeRect(left,top+h-3,width*[n[@"velocity"] doubleValue]/127,1),0xa54112);

 }

}
@end
// Keep the sequencer and waveform editor bound to the same selected track.
static void presentEditor(bool notes,bool collapsed=false,bool devices=false){
 CGFloat height=NSHeight(mainWindow.contentView.bounds)-Layout::top-(collapsed?0:Layout::editorHeight);
 if(scroll&&height>0&&height!=NSHeight(scroll.frame)){
  [scroll setFrameSize:NSMakeSize(NSWidth(scroll.frame),height)];
  [scroll sizeDocument];
 }
 auto v=engine.current();
 bool sampler=v&&v->sampler&&!v->audioLane;
 bool useDevices=v&&(devices||v->audioLane||[engine.project.tracks[engine.selected()][@"kind"] isEqual:@"return"]);
 devicePanel.hidden=collapsed||!useDevices;
 devicesTab.enabled=v!=nullptr;devicesTab.state=showingDevices();
 roll.hidden=collapsed||!v||useDevices||(sampler&&!notes);
 editorPanel.hidden=collapsed||useDevices||!sampler||notes;
 refreshDevices();
 closeEditor.title=collapsed?@"Show editor":@"Hide editor";
 samplerTab.enabled=sampler;editorSwitch.enabled=v&&!v->isReturn&&!v->audioLane;
 samplerTab.state=!editorPanel.hidden;editorSwitch.state=!roll.hidden;
 [roll bind];
}
