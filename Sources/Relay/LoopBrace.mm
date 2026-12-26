// Ruler-only preview. Never publish a partial drag to the audio thread.
// Tick bounds are absolute, even for a partially visible brace.
struct BraceDrag {
 enum Part {Create,Move,Left,Right} part=Create;
 NSDictionary *original=nil;
 uint64_t revision=0;
 double anchor=0;
 unsigned first=0,end=0;
 bool changed=false;

 void begin(double x,Timeline view,CGFloat lane){
  original=loopBrace;revision=documentRevision;anchor=x;changed=false;
  first=[original[@"startTick"] unsignedIntValue];
  end=[original[@"endTick"] unsignedIntValue];
  double a=view.fraction(first)*lane,b=view.fraction(end)*lane;
  double left=fabs(x-a),right=fabs(x-b);
  if(std::min(left,right)<=5)part=left<right?Left:Right;
  else part=x>a&&x<b?Move:Create;
 }
 void update(double x,Timeline view,NSEventModifierFlags flags,CGFloat lane){
  changed=fabs(x-anchor)>=2;
  if(!changed)return;
  double scale=view.duration/lane;
  unsigned grid=flags&NSEventModifierFlagOption?0:240;
  auto snap=[&](double t){
   return unsigned(std::min<uint64_t>(UINT32_MAX,BeatClock::snap(llround(std::clamp(t,0.,double(UINT32_MAX))),grid)));
  };
  unsigned a=[original[@"startTick"] unsignedIntValue],b=[original[@"endTick"] unsignedIntValue];
  auto tick=snap(view.first+x*scale);
  switch(part){
   case Left:first=std::min(tick,b);end=b;break;
   case Right:first=a;end=std::max(tick,a);break;
   case Move:first=std::min(snap(a+(x-anchor)*scale),UINT32_MAX-(b-a));end=first+(b-a);break;
   case Create:{
    auto start=snap(view.first+anchor*scale);
    first=std::min(start,tick);end=std::max(start,tick);break;
   }
  }
 }
 void finish(){
  bool valid=original==loopBrace&&revision==documentRevision;
  original=nil;
  if(!changed)return;
  if(!valid){showIssue(@"Loop changed. Drag again.");return;}
  @try{setBrace(first,end,part==Create||activeLoop(),nil,false);}
  @catch(NSException *e){showIssue(e.reason);}
 }
 void draw(Timeline view,CGFloat lane)const{
  using namespace Layout;
  bool preview=original&&changed&&original==loopBrace&&revision==documentRevision;
  double a=sidebar+lane*view.fraction(preview?first:[loopBrace[@"startTick"] unsignedIntValue]);
  double b=sidebar+lane*view.fraction(preview?end:[loopBrace[@"endTick"] unsignedIntValue]);
  unsigned color=activeLoop()||(preview&&part==Create)?RelayStyle::Accent:muted;
  fill(NSMakeRect(a,1,b-a,2),color);
  double cap=std::min(4.,(b-a)/2);
  fill(NSMakeRect(a,3,cap,4),color);
  fill(NSMakeRect(b-cap,3,cap,4),color);
 }
};
