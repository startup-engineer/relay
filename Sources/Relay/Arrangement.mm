#include "Timeline.h"
namespace Layout {
constexpr int width=1060,sidebar=208,lane=676,row=76,top=136;
constexpr unsigned paper=0xeeece4,casework=0xd9d7cd,graphite=0x242521,muted=0x585953;
static void fill(NSRect r,unsigned color){[ink(color)setFill];NSRectFill(r);}
static void type(NSString *s,CGFloat x,CGFloat y,unsigned color){
 [s drawAtPoint:NSMakePoint(x,y) withAttributes:@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(color)}];
}
static double tick(){return displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick();}
}

// Render from immutable inputs only. A worker can prepare the first page
// without touching an NSView, the live transport, or the active graph.
template<class Draw>
static CGImageRef laneBitmap(NSSize imageSize,CGFloat scale,Draw draw){
  auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  auto bitmap=CGBitmapContextCreate(nullptr,ceil(imageSize.width*scale),ceil(imageSize.height*scale),
                                    8,0,space,kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if(!bitmap)return nullptr;
  CGContextScaleCTM(bitmap,scale,scale);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:bitmap flipped:YES];
  draw();
  [NSGraphicsContext restoreGraphicsState];
  auto result=CGBitmapContextCreateImage(bitmap);
  CGContextRelease(bitmap);
  return result;
}
static void paintLane(const SampleData &sample,const SliceMap &slices,bool sampler,bool loop,
                      bool quiet,NSDictionary *clip,double first,NSRect bounds,CGFloat scale,
                      double sampleRate,unsigned tempo){
 using namespace Layout;
 unsigned frames=unsigned(sample.pcm.size()/2);
 NSArray *notes=clip[@"notes"];
 Timeline page{first};
 double w=NSWidth(bounds),h=NSHeight(bounds);
 double fpt=BeatClock{sampleRate,double(tempo)}.framesPerTick();
 auto x=[&](double tick){return w*page.fraction(tick);};
 // Snap shared edges once in backing pixels. The waveform and notes keep
 // their absolute time coordinates, including across partial page cycles.
 auto cycle=[&](double start,double length,NSRect band,bool enabled,auto draw){
  double left=round(x(start)*scale)/scale;
  double right=round(x(start+length)*scale)/scale;
  if(right<=left)return;
  bool alternate=std::llround(start/length)%2!=0;
  NSRect box=NSMakeRect(left,NSMinY(band),right-left,NSHeight(band));
  [NSGraphicsContext saveGraphicsState];
  NSRectClip(box);
  fill(box,!enabled?0xd5d4cb:alternate?0xe4e2d9:paper);
  draw();
  if(left>0&&right-left>=4)fill(NSMakeRect(left,NSMinY(band),1,NSHeight(band)),0x85857c);
  [NSGraphicsContext restoreGraphicsState];
 };
 auto trace=[&](double start,WaveView source,NSRect band,double velocity,unsigned tone){
  double left=x(start),span=source.count/fpt*w/Timeline::span;
  if(left>=w||left+span<=0||span<=0)return;
  // Crop in frame space before generating the pixel envelope.
  unsigned skip=unsigned(std::max(0.,std::floor(-left*source.count/span)));
  unsigned end=unsigned(std::min(double(source.count),std::ceil((w-left)*source.count/span)));
  if(skip>=end)return;
  NSRect box=NSMakeRect(left+span*skip/source.count,NSMinY(band)+6,
                        span*(end-skip)/source.count,NSHeight(band)-12);
  auto path=stereoPath(sample,{source.start+skip,end-skip},box,scale,velocity);
  [path drawWithColor:ink(tone)];
 };
 const bool audio=sampler&&loop;
 NSRect band=bounds;
 // An unsequenced sampler still has a source. Show it once, outside
 // transport time, so it cannot be mistaken for a repeating clip.
 if(sampler&&!audio&&!notes.count){
  type(@"SOURCE   /   LOOP OFF",15,9,muted);
  auto preview=stereoPath(sample,{0,frames},NSMakeRect(15,26,204,h-36),scale,1);
  [preview drawWithColor:ink(0x85857c)];
 }
 if(audio){
  if(notes.count)band.size.height=h/2;
  double length=frames/fpt;
  // Subpixel loops can repeat hundreds of thousands of times per screen.
  if(w*length<Timeline::span){
   fill(band,paper);
   type(@"Short loop",8,NSMidY(band)-7,muted);
  }else page.cycles(length,true,[&](double start){
   cycle(start,length,band,true,[&]{
    trace(start,{0,frames},band,1,quiet?0xa4a399:graphite);
   });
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
   cycle(start,length,band,enabled,[&]{
    unsigned tone=quiet||!enabled?0x9e9d95:graphite;
    [ink(tone)setFill];
    for(NSDictionary *note in notes){
     double tick=start+[note[@"tick"] doubleValue],duration=[note[@"duration"] doubleValue];
     int key=[note[@"key"] intValue];
     if(tick+duration<=first||tick>=first+Timeline::span)continue;
     if(!sampler){
      double pos=hi==lo?.5:double(hi-key)/(hi-lo);
      NSRectFill(NSMakeRect(x(tick)+1,9+pos*(h-22),std::max(1.,x(tick+duration)-x(tick)-2),4));
     }else{
      unsigned i=unsigned(key)-slices.root;
      if(i>=slices.count)continue;
      unsigned a=slices.boundary(i,frames),b=slices.boundary(i+1,frames);
      trace(tick,{a,std::min(b-a,unsigned(std::round(duration*fpt)))},band,[note[@"velocity"] doubleValue]/127.,tone);
     }
    }
   });
  });
 }
 for(int i=1;i<32;i++){
  [[ink(graphite)colorWithAlphaComponent:i%4?.045:.15]setFill];
  NSRectFillUsingOperation(NSMakeRect(w*i/32,0,1/scale,h),NSCompositingOperationSourceOver);
 }
}

// Seed only the visible, unmuted full loops. Mixed clip lanes need the
// validated slice map from the live track and use the usual lazy path.
static NSDictionary *initialPages(RelayProject *next,const SampleBatch &batch,double sampleRate,
                                  CGFloat scale,unsigned capacity){
 using namespace Layout;
 if(!capacity||!next.tracks.count)return @{};
 unsigned selected=0;
 for(unsigned i=0;i<next.tracks.count;i++){
  if([next.tracks[i][@"solo"] boolValue])return @{};
  if([next.tracks[i][@"id"] isEqual:next.selected])selected=i;
 }
 NSMutableDictionary *pages=[NSMutableDictionary dictionary];
 NSRect box=NSMakeRect(0,0,lane,row);
 unsigned start=selected>=capacity?selected-capacity+1:0;
 for(unsigned i=start;i<next.tracks.count&&i<start+capacity;i++){
  NSDictionary *track=next.tracks[i];
  if(batch[i].pcm.empty()||track[@"clip"]||![track[@"loopEnabled"] boolValue]||[track[@"mute"] boolValue])continue;
  auto image=laneBitmap(box.size,scale,[&]{
   paintLane(batch[i],SliceMap{},true,true,false,nil,0,box,scale,sampleRate,next.bpm);
  });
  if(image)pages[@(i)]=CFBridgingRelease(image);
 }
 return [pages copy];
}

// The horizontal origin is always an absolute transport tick. Never stretch an
// audio loop to a bar boundary; its period is the decoded frame count.
@interface ClipLane:Canvas {
 CGImageRef pageImage;
 CGFloat imageScale;
 NSSize imageSize;
 double imageFirst;
 uint64_t imageRevision;
 BOOL imageQuiet,imageLoop;
 unsigned imageTempo;
}
-(void)paintPage:(CGFloat)scale;
-(void)seedImage:(CGImageRef)image scale:(CGFloat)scale;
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
-(void)dealloc{CGImageRelease(pageImage);}
-(BOOL)pageIsCurrent{
 if(_index>=engine.published||!pageImage)return NO;
 auto &track=*engine.voices[_index];
 return imageFirst==_first&&imageQuiet==_quiet&&imageRevision==track.laneRevision&&
        imageTempo==engine.transport.bpm()&&imageLoop==track.playing.load();
}
-(void)drawRect:(NSRect)rect{
 if(_index>=engine.published||NSIsEmptyRect(self.bounds))return;
 NSRectClip(self.bounds);
 CGFloat scale=std::max(1.,self.window.backingScaleFactor);
 // Keep one backing-resolution page per lane. Scroll exposure only copies
 // pixels. The cursor and meters are independent siblings.
 if(![self pageIsCurrent]||imageScale!=scale||!NSEqualSizes(imageSize,self.bounds.size)){
  CGImageRelease(pageImage);pageImage=nullptr;
  imageSize=self.bounds.size;imageFirst=_first;imageQuiet=_quiet;
  auto &track=*engine.voices[_index];
  imageRevision=track.laneRevision;imageScale=scale;
  imageLoop=track.playing.load();imageTempo=engine.transport.bpm();
  pageImage=laneBitmap(imageSize,scale,[&]{[self paintPage:scale];});
 }
 if(pageImage)CGContextDrawImage(NSGraphicsContext.currentContext.CGContext,self.bounds,pageImage);
 else [self paintPage:scale];
}
-(void)paintPage:(CGFloat)scale{
 auto &v=*engine.voices[_index];
 paintLane(v.sample,v.slices,v.sampler!=nullptr,v.playing.load(),_quiet,
           engine.project.tracks[_index][@"clip"],_first,self.bounds,scale,rate,engine.transport.bpm());
}
-(void)seedImage:(CGImageRef)image scale:(CGFloat)scale{
 if(!image)return;
 CGImageRelease(pageImage);
 pageImage=CGImageRetain(image);
 imageSize=self.bounds.size;imageScale=scale;
 imageRevision=engine.voices[_index]->laneRevision;
 imageTempo=engine.transport.bpm();imageFirst=0;imageQuiet=NO;imageLoop=YES;
}
@end

@interface Ruler:Canvas {
 Playhead *cursor;
 double first;
 uint64_t revision;
 double previousDisplay;
}
@property(nonatomic,readonly) uint64_t displayGaps;
@property(nonatomic,readonly) double lastGapMs;
@property(nonatomic,readonly) NSMutableArray *recentGaps;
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
 // Count missed UI updates separately from audio callback overruns.
 if(sender){
  double current=CACurrentMediaTime();
  if(refreshTime){firstDisplayMs=(current-refreshTime)*1000;refreshTime=0;}
  bool visible=self.window.occlusionState&NSWindowOcclusionStateVisible;
  if(visible&&previousDisplay&&current-previousDisplay>.050){
   ++_displayGaps;
   _lastGapMs=(current-previousDisplay)*1000;
   if(!_recentGaps)_recentGaps=[NSMutableArray array];
   if(_recentGaps.count==8)[_recentGaps removeObjectAtIndex:0];
   [_recentGaps addObject:@{@"gapMs":@(_lastGapMs),@"lastEvent":lastLoadEvent,
     @"sinceEventMs":@((current-lastLoadTime)*1000),@"sinceLaunchMs":@((current-launchTime)*1000)}];
  }
  previousDisplay=visible?current:0;
 }
 if(!cursor)cursor=playhead(self.superview,top-2,NSHeight(scroll.frame)+2,0xbc4815);
 auto now=tick();
 auto page=Timeline::at(now);
 if(first!=page.first||revision!=documentRevision||!sender){
  if(first!=page.first)self.needsDisplay=YES;
  first=page.first;revision=documentRevision;
  bool solo=false;
  for(unsigned i=0;i<engine.published;i++)solo|=engine.voices[i]->mix.solo.load();
  for(NSView *strip in [scroll.documentView subviews]){
   for(NSView *view in strip.subviews)if([view isKindOfClass:ClipLane.class]){
    ClipLane *laneView=(ClipLane*)view;
    if(laneView.index>=engine.published)continue;
    auto &mix=engine.voices[laneView.index]->mix;
    laneView.quiet=mix.mute||(solo&&!mix.solo);
    laneView.first=first;
    if(![laneView pageIsCurrent])laneView.needsDisplay=YES;
   }
  }
 }
 moveLine(cursor,engine.published?sidebar+lane*page.fraction(now):-1);
}
@end
