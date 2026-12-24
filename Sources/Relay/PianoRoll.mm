// One bar per page. Never retain a render object across AppKit events.
namespace Roll {
constexpr int x=120,y=128,w=768,h=22,rows=16,bar=BeatClock::bar;
inline unsigned grid(NSInteger index){return 480u>>index;}
inline int column(double px){return int(std::floor((px-x)*bar/w));}
inline int row(double py){return rows-1-int(std::floor((py-y)/h));}
inline CGFloat pixel(int tick){return x+double(tick)*w/bar;}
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
 NSDictionary *doc,*draft;
 NSTextField *heading,*timeLabel,*pageLabel,*velocityLabel,*hint;
 NSPopUpButton *tempo,*bars,*snap;
 NSButton *enabled,*loop,*follow;
 NSSlider *velocity;
}
@property(nonatomic) double refreshHz;
-(void)bind;
-(void)tick;
@end
static PianoRoll *roll;
static NSWindow *rollWindow;
@implementation PianoRoll
-(NSButton*)control:(NSString*)title x:(int)x y:(int)y width:(int)w action:(SEL)action {
 auto b=button(self,title,NSMakeRect(x,y,w,30),action);b.target=self;return b;
}
-(NSPopUpButton*)menuAt:(int)x width:(int)w action:(SEL)action {
 auto m=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(x,59,w,28) pullsDown:NO];
 m.target=self;m.action=action;[self addSubview:m];return m;
}
-(NSButton*)check:(NSString*)title at:(int)x{
 auto b=[NSButton checkboxWithTitle:title target:self action:@selector(options:)];
 b.frame=NSMakeRect(x,61,88,24);[self addSubview:b];return b;
}
-(instancetype)initWithFrame:(NSRect)frame {
 if(!(self=[super initWithFrame:frame]))return nil;
 line=playhead(self,Roll::y-5,Roll::h*Roll::rows+5,0xff8874);
 heading=label(self,@"",NSMakeRect(22,18,420,32),20,white);
 timeLabel=label(self,@"",NSMakeRect(445,22,160,24),14,mint);
 for(int i=0;i<3;i++)button(self,(@[@"Play",@"Pause",@"Stop"])[i],NSMakeRect(620+90*i,15,88,32),@selector(loops:),i==0?1:i==1?0:2);
 tempo=[self menuAt:18 width:102 action:@selector(tempo:)];
 for(int i=30;i<=300;i++)[tempo addItemWithTitle:[NSString stringWithFormat:@"%d BPM",i]];
 tempo.toolTip=@"Changing tempo stops and rewinds. Audio loops keep their original speed.";
 bars=[self menuAt:125 width:88 action:@selector(options:)];
 for(int i=1;i<=16;i++)[bars addItemWithTitle:[NSString stringWithFormat:@"%d bar%@",i,i==1?@"":@"s"]];
 snap=[self menuAt:218 width:112 action:@selector(redraw:)];
 [snap addItemsWithTitles:@[@"Grid  1/8",@"Grid  1/16",@"Grid  1/32"]];[snap selectItemAtIndex:1];
 enabled=[self check:@"Enabled" at:344];loop=[self check:@"Loop" at:435];
 follow=[self check:@"Follow" at:507];follow.action=@selector(tick:);follow.state=NSControlStateValueOn;
 [self control:@"‹" x:626 y:57 width:44 action:@selector(page:)].tag=-1;
 pageLabel=label(self,@"",NSMakeRect(674,64,91,20),12,white);pageLabel.alignment=NSTextAlignmentCenter;
 [self control:@"›" x:768 y:57 width:44 action:@selector(page:)].tag=1;
 [self control:@"−" x:814 y:57 width:40 action:@selector(keys:)].tag=-12;
 [self control:@"+" x:854 y:57 width:40 action:@selector(keys:)].tag=12;
 velocityLabel=label(self,@"",NSMakeRect(24,496,112,24),13,mint);
 velocity=[NSSlider sliderWithValue:100 minValue:1 maxValue:127 target:self action:@selector(level:)];
 velocity.frame=NSMakeRect(139,492,161,26);velocity.continuous=NO;[self addSubview:velocity];
 [self control:@"Delete note" x:318 y:489 width:120 action:@selector(remove:)];
 hint=label(self,@"",NSMakeRect(448,496,450,24),12,dim);
 label(self,@"Click to add   ·   Drag to move   ·   Drag right edge for length   ·   Right-click to delete   ·   − / + shifts key range",NSMakeRect(24,533,870,22),12,dim);
 return self;
}
-(void)bind {
 auto v=engine.current();
 uint64_t next=v?v->port.id:0;
 NSDictionary *value=v?engine.project.tracks[engine.selected()][@"clip"]:nil;
 if(next!=token){
  token=next;page=0;low=v&&v->sampler?std::min(112u,v->slices.root):48;doc=nil;
 }
 if(!doc||(value&&value!=doc)){
  doc=value?:emptyClip();selection=-1;draft=nil;dragging=NO;
  hint.stringValue=@"";
 }
 heading.stringValue=v?engine.project.tracks[engine.selected()][@"name"]:@"Select a track in Relay";
 [tempo selectItemAtIndex:engine.transport.bpm()-30];
 [bars selectItemAtIndex:[doc[@"bars"] intValue]-1];
 enabled.state=[doc[@"enabled"] boolValue];loop.state=[doc[@"loop"] boolValue];
 page=std::min(page,[doc[@"bars"] intValue]-1);
 self.needsDisplay=YES;[self tick];
}
-(void)tick:(id)sender{[self tick];}
-(void)redraw:(id)sender{self.needsDisplay=YES;}
-(void)updateCursor:(id)sender{
 if(!self.window.visible)return;
 auto now=CACurrentMediaTime();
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
 double pos=displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick();
 int count=[doc[@"bars"] intValue];
 if(loop.state)pos=fmod(pos,count*Roll::bar);
 if(follow.state&&engine.transport.running()&&!dragging){
  int next=std::min(int(pos/Roll::bar),count-1);
  if(page!=next){page=next;self.needsDisplay=YES;}
 }
 pos-=page*Roll::bar;
 moveLine(line,pos>=0&&pos<Roll::bar?Roll::x+pos*Roll::w/Roll::bar:-1);
}
-(void)tick {
 auto p=BeatClock{rate,double(engine.transport.bpm())}.position(uint64_t(displayedFrame()));
 updateLabel(timeLabel,[NSString stringWithFormat:@"%@  %llu . %u . %03u",engine.transport.running()?@"▶":@"Ⅱ",p.bar,p.beat,p.tick]);
 updateLabel(pageLabel,[NSString stringWithFormat:@"Bar %d / %@",page+1,doc[@"bars"]]);
 updateLabel(velocityLabel,[NSString stringWithFormat:@"Velocity   %d",velocity.intValue]);
}
-(void)tempo:(id)sender{
 engine.setBpm(unsigned(tempo.indexOfSelectedItem)+30);
 changed(@"Tempo updated   /   Audio loops retain their recorded speed");[self tick];
}
-(void)commit:(NSDictionary*)value index:(int)index {
 auto v=engine.current();if(!v||v->port.id!=token){[self bind];return;}
 @try{
  engine.setClip(unsigned(engine.selected()),value);
  doc=value;selection=index;hint.stringValue=@"";
  changed(@"Sequencer   /   Clip updated");
 }@catch(NSException *e){hint.stringValue=e.reason;NSBeep();}
 [self bind];
}
-(void)options:(id)sender {
 NSMutableDictionary *m=[doc mutableCopy];m[@"bars"]=@(bars.indexOfSelectedItem+1);
 m[@"enabled"]=@(enabled.state==NSControlStateValueOn);m[@"loop"]=@(loop.state==NSControlStateValueOn);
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
-(void)remove:(id)sender{[self writeNote:nil];}
-(int)hit:(NSPoint)p {
 int key=low+Roll::row(p.y),tick=page*Roll::bar+Roll::column(p.x),i=0;
 for(NSDictionary *n in doc[@"notes"]){
  int delta=tick-[n[@"tick"] intValue];
  if(key==[n[@"key"] intValue]&&delta>=0&&delta<[n[@"duration"] intValue])return i;
  ++i;
 }
 return -1;
}
-(BOOL)inside:(NSPoint)p{
 return token&&NSPointInRect(p,NSMakeRect(Roll::x,Roll::y,Roll::w,Roll::rows*Roll::h));
}
-(void)rightMouseDown:(NSEvent*)e{
 auto p=[self convertPoint:e.locationInWindow fromView:nil];if(![self inside:p])return;
 selection=[self hit:p];[self remove:nil];
}
-(void)mouseDown:(NSEvent*)e{
 auto p=[self convertPoint:e.locationInWindow fromView:nil];if(![self inside:p])return;
 selection=[self hit:p];anchor=page*Roll::bar+Roll::column(p.x);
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
 int tick=page*Roll::bar+Roll::column(p.x),step=Roll::grid(snap.indexOfSelectedItem);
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
 fill(self.bounds,bg);
 if(!token)return;
 auto v=engine.current();if(!v||v->port.id!=token)return;
 for(int i=0;i<rows;i++){
  int k=low+i,top=y+(rows-1-i)*h;
  unsigned slice=unsigned(k)-v->slices.root;
  bool mapped=!v->sampler||slice<v->slices.count;
  bool black=(0x54a>>(k%12))&1;
  fill(NSMakeRect(18,top,x-21,h-1),mapped?(black?0x212630:0x313844):0x191d24);
  text(noteName(k),26,top+4,mapped?white:dim);
  if(v->sampler&&mapped)text([NSString stringWithFormat:@"Cut %02u",slice+1],65,top+4,mint);
  for(int b=0;b<4;b++)fill(NSMakeRect(x+b*w/4,top,w/4,h-1),
    !mapped?0x191d24:(black?0x20242c:0x272c36)+(b%2?0x040404:0));
 }
 int step=grid(snap.indexOfSelectedItem);
 for(int t=0;t<bar;t+=step){
  bool major=t%BeatClock::ppq==0;
  fill(NSMakeRect(pixel(t),y,1,h*rows),major?0x586473:0x343b47);
  if(major)text([NSString stringWithFormat:@"%d.%d",page+1,1+t/960],pixel(t)+3,y-22,white);
 }
 text(@"KEY",26,y-22,dim);
 int i=0;
 for(NSDictionary *item in doc[@"notes"]){
  BOOL selected=i++==selection;
  auto n=selected&&draft?draft:item;
  int k=[n[@"key"] intValue]-low,t=[n[@"tick"] intValue]-page*bar;
  int end=t+[n[@"duration"] intValue];
  if(k<0||k>=rows||t>=bar||end<=0)continue;
  CGFloat left=pixel(std::max(0,t)),width=std::max(2.,pixel(std::min(bar,end))-left-1);
  int top=y+(rows-1-k)*h;
  [ink(selected?0xffca78:enabled.state?mint:dim)setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(left,top+1,width,h-3) xRadius:3 yRadius:3]fill];
  fill(NSMakeRect(left,top+h-5,width*[n[@"velocity"] doubleValue]/127,2),0x306760);
  if(width>30)text([n[@"velocity"] stringValue],left+4,top+2,bg);
 }

}
@end
static void showRoll(){
 if(!rollWindow){
  rollWindow=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,910,570)
    styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
    backing:NSBackingStoreBuffered defer:NO];
  rollWindow.title=@"Relay · Sequencer";rollWindow.releasedWhenClosed=NO;
  rollWindow.appearance=mainWindow.appearance;
  roll=[[PianoRoll alloc]initWithFrame:NSMakeRect(0,0,910,570)];
  rollWindow.contentView=roll;[rollWindow center];
  animateEditor(roll,@selector(updateCursor:));
 }
 [roll bind];[rollWindow makeKeyAndOrderFront:nil];
}
