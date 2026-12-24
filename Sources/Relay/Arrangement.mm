#include "Timeline.h"
namespace Layout {
constexpr int width=1060,sidebar=208,lane=676,row=76,top=136;
constexpr unsigned paper=0xeeeDE6,casework=0xdcdad1,graphite=0x242520,muted=0x605f59;
static void fill(NSRect r,unsigned color){[ink(color)setFill];NSRectFill(r);}
static void type(NSString *s,CGFloat x,CGFloat y,unsigned color){
 [s drawAtPoint:NSMakePoint(x,y) withAttributes:@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(color)}];
}
static double tick(){return displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick();}
}

// The horizontal origin is always an absolute transport tick. Never stretch an
// audio loop to a bar boundary; its period is the decoded frame count.
@interface ClipLane:Canvas
@property unsigned index;
@property double first;
@property BOOL quiet;
@end
@implementation ClipLane
-(NSInteger)tag{return _index;}
-(void)mouseDown:(NSEvent*)e{
 if(_index>=engine.published)return;
 auto target=NSApp.delegate;
 [NSApp sendAction:@selector(selectRow:) to:target from:self];
 if(e.clickCount==2)[NSApp sendAction:@selector(sequence:) to:target from:self];
}
-(void)drawRect:(NSRect)rect{
 using namespace Layout;
 if(_index>=engine.published)return;
 // Partial cycles deliberately start outside the page. AppKit can share
 // a backing store with the surrounding channel strip.
 NSRectClip(self.bounds);
 auto &v=*engine.voices[_index];
 NSDictionary *clip=engine.project.tracks[_index][@"clip"];
 NSArray *notes=clip[@"notes"];
 Timeline page{_first};
 double w=NSWidth(self.bounds),h=NSHeight(self.bounds);
 double scale=std::max(1.,self.window.backingScaleFactor);
 double fpt=BeatClock{rate,double(engine.transport.bpm())}.framesPerTick();
 auto x=[&](double tick){return w*page.fraction(tick);};
 const bool selected=engine.selected()==_index;
 // Distinct clip surfaces with an inset gap at each cycle, including repeats.
 auto outline=[&](double start,double end,NSRect band,bool enabled){
  double left=x(start),span=x(end)-left;
  if(span<1)return;
  NSRect box=NSMakeRect(left+.5,NSMinY(band)+3,std::max(1.,span-2),NSHeight(band)-6);
  auto path=[NSBezierPath bezierPathWithRoundedRect:box xRadius:3 yRadius:3];
  [ink(!enabled?0xd5d4cb:selected?0xfaf9f4:0xe8e7df)setFill];[path fill];
  [ink(selected?0x717269:0xb2b0a6)setStroke];path.lineWidth=1;[path stroke];
 };
 // Fit the entire trace inside its outline. Cropping would drop the
 // transient on the downbeat. Keep the same transform across page breaks.
 auto beginContent=[&](double start,double length){
  [NSGraphicsContext saveGraphicsState];
  double left=x(start),span=x(start+length)-left;
  if(span<=6)return;
  auto transform=[NSAffineTransform transform];
  [transform translateXBy:left+2 yBy:0];
  [transform scaleXBy:(span-5)/span yBy:1];
  [transform translateXBy:-left yBy:0];
  [transform concat];
 };
 auto trace=[&](double start,WaveView source,NSRect band,double velocity){
  double left=x(start),span=source.count/fpt*w/Timeline::span;
  if(left>=w||left+span<=0||span<=0)return;
  // Crop in frame space before generating the pixel envelope.
  unsigned skip=unsigned(std::max(0.,std::floor(-left*source.count/span)));
  unsigned end=unsigned(std::min(double(source.count),std::ceil((w-left)*source.count/span)));
  if(skip>=end)return;
  NSRect box=NSMakeRect(left+span*skip/source.count,NSMinY(band)+6,
                        span*(end-skip)/source.count,NSHeight(band)-12);
  auto path=stereoPath(v.sample,{source.start+skip,end-skip},box,scale,velocity);
  [path stroke];
 };
 const bool audio=v.sampler&&v.playing;
 NSRect band=self.bounds;
 // An unsequenced sampler still has a source. Show it once, outside
 // transport time, so it cannot be mistaken for a repeating clip.
 if(v.sampler&&!audio&&!notes.count){
  NSRect well=NSMakeRect(6,6,222,h-12);
  [ink(0x96968e)setStroke];
  CGFloat dash[]={3,3};
  auto border=[NSBezierPath bezierPathWithRect:NSInsetRect(well,.5,.5)];
  [border setLineDash:dash count:2 phase:0];[border stroke];
  type(@"SOURCE   /   LOOP OFF",15,9,muted);
  auto preview=stereoPath(v.sample,{0,v.length()},NSMakeRect(15,26,204,h-36),scale,1);
  [ink(0x85857c)setStroke];[preview stroke];
 }
 if(audio){
  if(notes.count)band.size.height=h/2;
  double length=v.length()/fpt;
  // Subpixel loops can repeat hundreds of thousands of times per screen.
  if(w*length<Timeline::span){
   outline(_first,_first+Timeline::span,band,true);
   type(@"Short loop",8,NSMidY(band)-7,muted);
  }else page.cycles(length,true,[&](double start){
   outline(start,start+length,band,true);
   beginContent(start,length);
   [ink(_quiet?0xa4a399:graphite)setStroke];trace(start,{0,v.length()},band,1);
   [NSGraphicsContext restoreGraphicsState];
  });
  band.origin.y=h/2;
 }
 if(notes.count){
  const bool enabled=[clip[@"enabled"] boolValue];
  double length=[clip[@"bars"] doubleValue]*BeatClock::bar;
  int lo=127,hi=0;
  for(NSDictionary *note in notes){
   int key=[note[@"key"] intValue];lo=std::min(lo,key);hi=std::max(hi,key);
  }
  page.cycles(length,[clip[@"loop"] boolValue],[&](double start){
   outline(start,start+length,band,enabled);
   beginContent(start,length);
   unsigned tone=_quiet||!enabled?0x9e9d95:graphite;
   [ink(tone)setStroke];[ink(tone)setFill];
   for(NSDictionary *note in notes){
    double tick=start+[note[@"tick"] doubleValue],duration=[note[@"duration"] doubleValue];
    int key=[note[@"key"] intValue];
    if(tick+duration<=_first||tick>=_first+Timeline::span)continue;
    if(!v.sampler){
     double pos=hi==lo?.5:double(hi-key)/(hi-lo);
     NSRectFill(NSMakeRect(x(tick)+1,9+pos*(h-22),std::max(1.,x(tick+duration)-x(tick)-2),4));
    }else{
     unsigned i=unsigned(key)-v.slices.root;
     if(i>=v.slices.count)continue;
     unsigned a=v.slices.boundary(i,v.length()),b=v.slices.boundary(i+1,v.length());
     trace(tick,{a,std::min(b-a,unsigned(std::round(duration*fpt)))},band,[note[@"velocity"] doubleValue]/127.);
    }
   }
   [NSGraphicsContext restoreGraphicsState];
  });
 }
 for(int i=1;i<32;i++){
  [[ink(graphite)colorWithAlphaComponent:i%4?.045:.15]setFill];
  NSRectFillUsingOperation(NSMakeRect(w*i/32,0,1/scale,h),NSCompositingOperationSourceOver);
 }
}
@end

@interface Ruler:Canvas {
 Playhead *cursor;
 double first;
 uint64_t revision;
}
-(void)advance:(id)sender;
@end
static Ruler *ruler;
@implementation Ruler
-(void)drawRect:(NSRect)rect{
 using namespace Layout;
 type(@"PEAK   /   dBFS",14,4,muted);
 type(@"LEVEL    /    PAN",sidebar+lane+12,4,muted);
 for(int i=0;i<Timeline::bars;i++){
  CGFloat x=sidebar+i*lane/double(Timeline::bars);
  fill(NSMakeRect(x,9,1,12),0x96968e);
  type([NSString stringWithFormat:@"%.0f",first/BeatClock::bar+i+1],x+5,3,muted);
 }
}
-(void)advance:(id)sender{
 using namespace Layout;
 if(!cursor)cursor=playhead(self.superview,top-2,NSHeight(scroll.frame)+2,0xbc4815);
 auto now=tick();
 auto page=Timeline::at(now);
 if(first!=page.first||revision!=documentRevision||!sender){
  first=page.first;revision=documentRevision;self.needsDisplay=YES;
  bool solo=false;
  for(unsigned i=0;i<engine.published;i++)solo|=engine.voices[i]->mix.solo.load();
  for(NSView *strip in [scroll.documentView subviews]){
   for(NSView *view in strip.subviews)if([view isKindOfClass:ClipLane.class]){
    ClipLane *laneView=(ClipLane*)view;
    if(laneView.index>=engine.published)continue;
    auto &mix=engine.voices[laneView.index]->mix;
    laneView.quiet=mix.mute||(solo&&!mix.solo);
    laneView.first=first;laneView.needsDisplay=YES;
   }
  }
 }
 moveLine(cursor,engine.published?sidebar+lane*page.fraction(now):-1);
}
@end
