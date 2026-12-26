#include "Timeline.h"
namespace Layout {
// The default width is only for initial construction and offscreen fixtures.
constexpr int width=1060,sidebar=212,lane=width-sidebar,row=60,top=136,editorHeight=287;
constexpr int zoomTools=170;
// Keep a drop target below full-height track lists.
static CGFloat documentHeight(CGFloat available,NSUInteger count){
 return std::max(available,CGFloat(row*(count+(count<32))));
}
constexpr int minWidth=992,minHeight=top+2*row+editorHeight;
constexpr unsigned paper=RelayStyle::Surface,casework=RelayStyle::Surface,graphite=RelayStyle::Text,muted=RelayStyle::Secondary;
static void fill(NSRect r,unsigned color){[ink(color)setFill];NSRectFill(r);}
static void type(NSString *s,CGFloat x,CGFloat y,unsigned color){
 [s drawAtPoint:NSMakePoint(x,y) withAttributes:@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium],NSForegroundColorAttributeName:ink(color)}];
}
}

#include "ArrangementGrid.mm"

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
// Placements are validated in ascending order, with no overlaps.
// Skip all clips ending before the viewport or pointer.
static NSUInteger firstMidiPlacement(NSArray *parts,double tick){
 NSUInteger lo=0,hi=parts.count;
 while(lo<hi){
  NSUInteger mid=lo+(hi-lo)/2;
  NSDictionary *p=parts[mid];
  if([p[@"startTick"] doubleValue]+midiDurationTicks(p)<=tick)lo=mid+1;
  else hi=mid;
 }
 return lo;
}
static void paintLane(const SampleData &sample,const SliceMap &slices,bool sampler,bool sourceEnabled,
                      bool quiet,NSDictionary *clip,double first,NSRect bounds,CGFloat scale,
                      double sampleRate,unsigned tempo,double durationTicks=Timeline::span,
                      const RegionSchedule *plan=nullptr,NSArray *rows=nil,NSDictionary *track=nil){
 using namespace Layout;
 unsigned frames=unsigned(sample.pcm.size()/2);
 clip=midiLane(clip,track[@"name"]);
 bool midi=hasMidi(clip);
 Timeline page{first,durationTicks};
 double w=NSWidth(bounds),h=NSHeight(bounds);
 double fpt=BeatClock{sampleRate,double(tempo)}.framesPerTick();
 auto x=[&](double tick){return w*page.fraction(tick);};
 unsigned base=TrackColors::base(track);
 unsigned tint=track[@"clipColor"]?TrackColors::rgb(track[@"clipColor"]):base;
 unsigned tone=quiet?muted:TrackColors::foreground(tint);
 auto boundary=[&](NSRect box,unsigned color){
  if(NSMinX(box)<0||NSWidth(box)<4)return;
  [[ink(color) colorWithAlphaComponent:.32] setFill];
  NSRectFillUsingOperation(NSMakeRect(NSMinX(box),NSMinY(box),1/scale,NSHeight(box)),NSCompositingOperationSourceOver);
 };
 // Snap shared edges once in backing pixels. The waveform and notes keep
 // their absolute time coordinates, including across partial page cycles.
 auto cycle=[&](double start,double length,NSRect band,bool enabled,auto draw){
  double left=round(x(start)*scale)/scale;
  double right=round(x(start+length)*scale)/scale;
  if(right<=left)return;
  NSRect box=NSMakeRect(left,NSMinY(band),right-left,NSHeight(band));
  [NSGraphicsContext saveGraphicsState];
  NSRectClip(box);
  fill(box,quiet||!enabled?RelayStyle::Selected:tint);
  draw();
  boundary(box,tone);
  [NSGraphicsContext restoreGraphicsState];
 };
 auto trace=[&](double start,WaveView source,NSRect band,double velocity,unsigned tone,const SampleData *asset=nullptr){
  double left=x(start),span=source.count/fpt*w/page.duration;
  if(left>=w||left+span<=0||span<=0)return;
  // Crop in frame space before generating the pixel envelope.
  unsigned skip=unsigned(std::max(0.,std::floor(-left*source.count/span)));
  unsigned end=unsigned(std::min(double(source.count),std::ceil((w-left)*source.count/span)));
  if(skip>=end)return;
  CGFloat inset=std::min(6.,NSHeight(band)*.12);
  NSRect box=NSMakeRect(left+span*skip/source.count,NSMinY(band)+inset,
                        span*(end-skip)/source.count,NSHeight(band)-2*inset);
  auto path=stereoPath(asset?*asset:sample,{source.start+skip,end-skip},box,scale,velocity);
  [path drawWithColor:ink(tone)];
 };
 const bool arranged=plan&&plan->active;
 const bool audio=sampler&&(arranged||sourceEnabled);
 NSRect band=bounds;
 // An unsequenced sampler still has a source. Show it once, outside
 // transport time, so it cannot be mistaken for a repeating clip.
 if(sampler&&frames&&!audio&&!midi&&x(0)>-230){
  type(@"SOURCE OFF",15+x(0),9,muted);
  auto preview=stereoPath(sample,{0,frames},NSMakeRect(15+x(0),26,204,h-36),scale,1);
  [preview drawWithColor:ink(muted)];
 }
 if(audio){
  if(midi)band.size.height=h/2;
  if(arranged){
    auto it=plan->firstAfter(first*fpt);
    for(;it!=plan->spans.end();++it){
     const auto &span=*it;
     double a=span.start/fpt,b=span.end/fpt;
     if(a>=first+page.duration)break;
     NSDictionary *r=rows[it-plan->spans.begin()];
     double left=round(x(a)*scale)/scale,right=round(x(b)*scale)/scale;
     if(right<=left)continue;
     NSRect box=NSMakeRect(left,0,right-left,NSHeight(band));
     [NSGraphicsContext saveGraphicsState];NSRectClip(box);
     unsigned color=r[@"color"]?TrackColors::rgb(r[@"color"]):base;
     unsigned foreground=quiet?muted:TrackColors::foreground(color);
     fill(box,quiet?RelayStyle::Selected:color);
     // Keep waveform geometry independent of zoom, even below one glyph.
     constexpr CGFloat labelHeight=15;
     bool warpLabel=r[@"warp"]&&right-left>=105;
     if(warpLabel)RelayStyle::text(@"WARP",NSMakeRect(right-35,0,32,labelHeight),
                      9,foreground,true,NSFontWeightSemibold,NSTextAlignmentRight);
     RelayStyle::text(r[@"name"]?:r[@"id"],NSMakeRect(left+3,0,right-left-6-(warpLabel?36:0),labelHeight),
                      10,foreground,true,NSFontWeightMedium,NSTextAlignmentLeft);
     auto audioBox=band;
     audioBox.origin.y+=labelHeight;audioBox.size.height-=labelHeight;
     if(!span.period)trace(a,{span.source,span.count},audioBox,1,foreground,span.asset);
     else{
      double pixel=fpt*page.duration/(w*scale);
      if(span.devicePeriod()<pixel)fill(NSMakeRect(left,NSMidY(audioBox),right-left,1),foreground);
      else{
       unsigned from=std::max(double(span.start),floor(first*fpt));
       unsigned to=std::min(double(span.end),ceil((first+page.duration)*fpt));
       if(from<to)span.slices(from,to,[&](unsigned at,unsigned source,unsigned n){
        trace(at/fpt,{source,n},audioBox,1,foreground,span.asset);
       });
      }
     }
     boundary(box,foreground);
     [NSGraphicsContext restoreGraphicsState];
    }
  }else{
   if(first*fpt<frames)cycle(0,frames/fpt,band,true,[&]{trace(0,{0,frames},band,1,tone);});
  }
  band.origin.y=h/2;
 }
 if(!midi)return;
 auto paintPart=[&](NSDictionary *part,double start){
  bool enabled=[clip[@"enabled"] boolValue]&&[part[@"enabled"] boolValue];
  double length=midiDurationTicks(part);
  double source=[part[@"bars"] doubleValue]*BeatClock::bar;
  if(start+length<=first)return;
  cycle(start,length,band,enabled,[&]{
   unsigned color=enabled?tone:muted;
   NSRect content=band;
   if(part[@"name"]){
    RelayStyle::text(part[@"name"],NSMakeRect(x(start)+3,NSMinY(band),x(start+length)-x(start)-6,15),
                     10,color,true,NSFontWeightMedium,NSTextAlignmentLeft);
    content.origin.y+=15;content.size.height-=15;
   }
   NSArray *notes=part[@"notes"];
   int lo=127,hi=0;
   if(!sampler)for(NSDictionary *note in notes){
    int key=[note[@"key"] intValue];lo=std::min(lo,key);hi=std::max(hi,key);
   }
   if(!notes.count||w*source<page.duration)return;
   [ink(color)setFill];
   double visible=start+std::max(0.,floor((first-start)/source))*source;
   double end=std::min(start+length,first+page.duration);
   for(double base=visible;base<end;base+=source)for(NSDictionary *note in notes){
    double tick=base+[note[@"tick"] doubleValue];
    double duration=std::min([note[@"duration"] doubleValue],start+length-tick);
    if(duration<=0)continue;
    int key=[note[@"key"] intValue];
    if(tick+duration<=first||tick>=first+page.duration)continue;
    if(!sampler){
     double pos=hi==lo?.5:double(hi-key)/(hi-lo);
     NSRectFill(NSMakeRect(x(tick)+1,NSMinY(content)+6+pos*(NSHeight(content)-16),
                           std::max(1.,x(tick+duration)-x(tick)-2),4));
    }else{
     unsigned i=unsigned(key)-slices.root;
     if(i>=slices.count)continue;
     unsigned a=slices.boundary(i,frames),b=slices.boundary(i+1,frames);
     trace(tick,{a,std::min(b-a,unsigned(std::round(duration*fpt)))},content,[note[@"velocity"] doubleValue]/127.,color);
    }
   }
  });
 };
 NSArray *parts=clip[@"placements"];
 for(NSUInteger i=firstMidiPlacement(parts,first);i<parts.count;i++){
  NSDictionary *part=parts[i];
  double start=[part[@"startTick"] doubleValue];
  if(start>=first+page.duration)break;
  paintPart(part,start);
 }

}

static bool anySolo(const TrackGraph &graph){
 for(unsigned i=0;i<graph.size();i++)if(graph[i]->mix.solo)return true;
 return false;
}
static bool quietLane(const Track &track,bool solo){
 return track.mix.mute||(solo&&!track.mix.solo);
}

// AppKit may draw offscreen layers when attaching a new document. Prepare
// one page per strip from the validated graph, including chopped and MIDI lanes.
static NSDictionary *initialPages(RelayProject *next,const TrackGraph &graph,double sampleRate,CGFloat scale,CGFloat laneWidth=Layout::lane){
 using namespace Layout;
 NSMutableDictionary *pages=[NSMutableDictionary dictionary];
 NSRect box=NSMakeRect(0,0,laneWidth,row);
 bool solo=anySolo(graph);
 for(unsigned i=0;i<graph.size();i++)@autoreleasepool{
  auto &v=*graph[i];
  auto image=laneBitmap(box.size,scale,[&]{
   paintLane(v.sample,v.slices,v.sampler!=nullptr,v.playing.load(),quietLane(v,solo),
             next.tracks[i][@"clip"],0,box,scale,sampleRate,next.bpm,Timeline::span,&v.regions,next.tracks[i][@"regions"],next.tracks[i]);
  });
  if(image)pages[@(i)]=CFBridgingRelease(image);
 }
 return [pages copy];
}

// Source playback starts at zero and ends at the exact decoded frame count.
static bool hitsSource(const Track &v,double tick){
 return v.playing&&tick>=0&&tick*BeatClock{rate,double(engine.transport.bpm())}.framesPerTick()<v.length();
}
// An intermediate zoom level is used once. Draw its exact visible interval
// directly, retaining the pan cache for the settled view.
static bool interpolatingScale=false;
@interface ClipLane:Canvas {
 // Adjacent tiles share the same content key. Their origins stay aligned
 // to absolute time while the viewport slides over them.
 CGImageRef images[2];
 double origins[2],imageDuration;
 CGFloat imageScale;
 NSSize imageSize;

 uint64_t imageRevision,detailRevision;
 BOOL imageQuiet,imageSource;
 unsigned imageTempo;
 NSDictionary *dragSource,*pendingEdit;
 NSUInteger warpHandle;
 NSNumber *warpPreview;
 NSDictionary *midiDrag;
 Playhead *rangeTint;
 NSEvent *rangeDown;
 NSDictionary *deferredClip;
 NSString *rangeToken;
 uint64_t rangeAnchor,rangeEnd;
 unsigned rangeGrid;
 double midiDown;
 BOOL midiResize,copyDrag;
 NSString *dragTrack,*dragToken;
 Playhead *transferPreview;
 NSNumber *midiDestination;
 double downX,previewStart,previewEnd;
 int dragEdge;
 uint64_t dragRevision;
}
-(void)paintPage:(CGFloat)scale at:(double)tick;
-(void)previewTransfer:(NSEvent*)event x:(double)x width:(double)width;
-(void)seedImage:(CGImageRef)image scale:(CGFloat)scale;
@property unsigned index;
@property double first;
@property double duration;
@property BOOL quiet;
@property BOOL pendingDisplay;
@end
@interface ClipLane (RangeEditing)
-(BOOL)beginRange:(NSEvent*)event;
-(void)dragRange:(NSEvent*)event;
-(void)finishRange:(NSEvent*)event;
-(void)syncRange;
-(void)drawClipSet;
-(void)cancelRange;
@end
static void drawRangeRuler(Timeline view,CGFloat width);
@interface ClipLane (WarpEditing)
-(void)warpAction:(NSMenuItem*)sender;
-(void)addWarpActions:(NSMenu*)menu track:(NSString*)track row:(NSDictionary*)r frame:(unsigned)frame tolerance:(double)tolerance;
@end
@interface ClipLane (RegionEditing)
-(NSDictionary*)hitRegion:(NSPoint)p frame:(unsigned*)frame edge:(int*)edge;
-(BOOL)beginRegion:(NSEvent*)event;
-(void)dragRegion:(NSEvent*)event;
-(void)finishRegion;
-(void)drawRegionSelection;
-(NSMenu*)regionMenu:(NSEvent*)event;
-(void)regionAction:(NSMenuItem*)sender;
@end
@interface ClipLane (MidiEditing)
-(NSDictionary*)midiPart:(NSPoint)p;
-(BOOL)beginMidi:(NSEvent*)event;
-(void)dragMidi:(NSEvent*)event;
-(void)finishMidi;
-(void)drawMidiSelection;
-(void)addMidiActions:(NSMenu*)menu at:(NSPoint)point;
@end
@implementation ClipLane
-(instancetype)initWithFrame:(NSRect)frame{
 if((self=[super initWithFrame:frame]))_duration=Timeline::span;
 return self;
}
-(void)previewTransfer:(NSEvent*)event x:(double)x width:(double)width{
 NSView *surface=self.enclosingScrollView.documentView;
 auto point=[surface convertPoint:event.locationInWindow fromView:nil];
 NSInteger row=NSInteger(floor(point.y/Layout::row));
 dragTrack=nil;transferPreview.hidden=YES;
 if(row<0||row>=engine.voices.size())return;
 dragTrack=engine.project.tracks[row][@"id"];
 if(row==_index)return;
 if(!transferPreview){
  transferPreview=playhead(surface,0,Layout::row,RelayStyle::Accent);
  transferPreview.alphaValue=.25;
 }
 double left=std::max(0.,x),right=std::min(NSWidth(self.bounds),x+width);
 if(right<=left)return;
 transferPreview.frame=NSMakeRect(Layout::sidebar+left,row*Layout::row,right-left,Layout::row);
 transferPreview.hidden=NO;
}
-(NSInteger)tag{return _index;}
-(void)mouseDown:(NSEvent*)e{
 editFocus={};
 if(_index>=engine.voices.size()||[self beginRange:e])return;
 [self selectAt:e];
}
-(void)selectAt:(NSEvent*)e{
 if([self beginMidi:e]||[self beginRegion:e])return;
 auto target=NSApp.delegate;
 [NSApp sendAction:@selector(selectRow:) to:target from:self];
 if(e.clickCount==2)[NSApp sendAction:@selector(sequence:) to:target from:self];
 // Full sources have no placement ID.
 auto &voice=*engine.voices[_index];
 auto t=engine.project.tracks[_index];
 NSDictionary *clip=t[@"clip"];
 NSPoint point=[self convertPoint:e.locationInWindow fromView:nil];
 double tick=_first+point.x*_duration/NSWidth(self.bounds);
 if(voice.playing&&(!hasMidi(clip)||point.y<NSHeight(self.bounds)/2)){
  if(hitsSource(voice,tick))clipCue={ClipCue::Source,t[@"id"],nil};
 }
}
-(void)mouseDragged:(NSEvent*)e{
 if(rangeDown)[self dragRange:e];else if(midiDrag)[self dragMidi:e];else if(dragSource)[self dragRegion:e];
}
-(void)mouseUp:(NSEvent*)e{
 if(rangeDown)[self finishRange:e];else if(midiDrag)[self finishMidi];else if(dragSource)[self finishRegion];
}
-(NSMenu*)menuForEvent:(NSEvent*)event{return [self regionMenu:event];}
-(void)clearImages{
 for(auto &image:images){CGImageRelease(image);image=nullptr;}
}
-(void)dealloc{[self clearImages];}
-(BOOL)contentIsCurrent{
 if(_index>=engine.voices.size())return NO;
 auto &track=*engine.voices[_index];
 return imageDuration==_duration&&imageQuiet==_quiet&&imageRevision==track.laneRevision&&
        detailRevision==track.regions.detailRevision()&&
        imageTempo==engine.transport.bpm()&&imageSource==track.playing.load();
}
-(CGImageRef)cachedTile:(double)tick{
 auto &track=*engine.voices[_index];
 NSDictionary *clip=engine.project.tracks[_index][@"clip"];
 for(unsigned i=0;i<2;i++){
  if(!images[i])continue;
  double delta=tick-origins[i];
  if(!delta)return images[i];
  if(track.regions.active)continue;
  // Empty tiles past the source can be shared. Never repeat audio.
  if(std::fmod(delta,_duration)!=0)continue;
  if(imageSource){
   if(hitsSource(track,std::min(tick,origins[i])))continue;
  }
  if(hasMidi(clip))continue;
  else if(track.sampler&&!imageSource&&(tick==0||origins[i]==0))continue;
  return images[i];
 }
 return nullptr;
}
-(BOOL)pageIsCurrent{
 if(![self contentIsCurrent])return NO;
 double start=Timeline::at(_first,_duration).first;
 return [self cachedTile:start]&&(_first==start||[self cachedTile:start+_duration]);
}
-(void)viewDidEndLiveResize{
 [super viewDidEndLiveResize];
 if(!NSEqualSizes(imageSize,self.bounds.size))self.needsDisplay=YES;
}
-(void)drawRect:(NSRect)rect{
 if(_index>=engine.voices.size()||NSIsEmptyRect(self.bounds))return;
 auto timing=uiStats.measure(DesktopStats::LanePaint);
 NSRectClip(self.bounds);
 CGFloat scale=std::max(1.,self.window.backingScaleFactor);
 drawArrangementGrid({_first,_duration},self.bounds,scale);
 if(interpolatingScale){
  [self paintPage:scale at:_first];
  return;
 }
 // Stretch valid tiles for transient widths. Rebuild once after a live drag.
 bool preview=self.inLiveResize&&imageScale==scale&&[self pageIsCurrent];
 if(!preview&&(![self contentIsCurrent]||imageScale!=scale||!NSEqualSizes(imageSize,self.bounds.size))){
  [self clearImages];
  imageDuration=_duration;imageSize=self.bounds.size;imageQuiet=_quiet;
  auto &track=*engine.voices[_index];
  imageRevision=track.laneRevision;detailRevision=track.regions.detailRevision();imageScale=scale;
  imageSource=track.playing.load();imageTempo=engine.transport.bpm();
 }
 auto ctx=NSGraphicsContext.currentContext.CGContext;
 // Round the shared edge once so opposite half-pixel ties cannot open a seam.
 double start=Timeline::at(_first,_duration).first;
 double w=NSWidth(self.bounds);
 double x=-round((_first-start)*w*scale/_duration)/scale;
 for(double tick=start;tick<_first+_duration;tick+=_duration,x+=w){
  NSRect box=NSOffsetRect(self.bounds,x,0);
  if(!NSIntersectsRect(rect,box))continue;
  auto image=[self cachedTile:tick];
  if(!image){
   unsigned slot=uint64_t(tick/_duration)%2;
   CGImageRelease(images[slot]);
   origins[slot]=tick;
   images[slot]=image=laneBitmap(imageSize,scale,[&]{[self paintPage:scale at:tick];});
  }
  if(image)CGContextDrawImage(ctx,box,image);
  else{
   CGContextSaveGState(ctx);CGContextTranslateCTM(ctx,x,0);NSRectClip(self.bounds);
   [self paintPage:scale at:tick];CGContextRestoreGState(ctx);
  }
 }
 if(selectedClips.count)[self drawClipSet];
 else{[self drawRegionSelection];[self drawMidiSelection];}
}
-(void)paintPage:(CGFloat)scale at:(double)tick{
 auto &v=*engine.voices[_index];
 paintLane(v.sample,v.slices,v.sampler!=nullptr,v.playing.load(),_quiet,
           engine.project.tracks[_index][@"clip"],tick,self.bounds,scale,rate,engine.transport.bpm(),_duration,
           &v.regions,engine.project.tracks[_index][@"regions"],engine.project.tracks[_index]);
}
-(void)seedImage:(CGImageRef)image scale:(CGFloat)scale{
 // The width may have changed while the worker prepared this project.
 if(!image||_duration!=Timeline::span||CGImageGetWidth(image)!=ceil(NSWidth(self.bounds)*scale))return;
 [self clearImages];
 images[0]=CGImageRetain(image);origins[0]=0;
 imageDuration=_duration;imageSize=self.bounds.size;imageScale=scale;
 imageRevision=engine.voices[_index]->laneRevision;
 imageTempo=engine.transport.bpm();imageQuiet=_quiet;
 imageSource=engine.voices[_index]->playing.load();
}
@end

// Ruler and strips use identical column geometry. Page only the sends,
// keeping the timeline, gain and pan fixed even on a 32-track project.
static NSArray<NSDictionary*> *returnColumns;
static NSUInteger firstSend;
static RelayButton *nextSends;
static NSDictionary *sendColumn(unsigned slot){
 NSUInteger n=firstSend+slot;
 return n<returnColumns.count?returnColumns[n]:nil;
}
static NSRect mixerFace(unsigned column){
 constexpr int x[]={8,60,104,149,194};
 return NSMakeRect(x[column],32,x[column+1]-x[column]-4,21);
}
// Lane views exist only for exposed rows in automation mode. The editor
// shares the timeline transform but never redraws waveform tiles on a drag.
static RelayButton *automationKey;
static bool automationMode=false;
@class AutomationLane;
@interface AutomationFader:RelayFader
@end
// Built once per track-list change. Keep references to the views that
// change during playback instead of rediscovering them by class or tag.
@interface TrackStrip:Canvas {
 RelayButton *_selectKey,*_source,*_arm,*_flags[2];
 RelayFader *_faders[2];
 RelayFader *_sends[2];
 RelayButton *_parameter;
 AutomationLane *_envelope;
}
@property(nonatomic,readonly) Monitor *meter;
@property(nonatomic,strong) ClipLane *wave;
-(instancetype)initWithIndex:(unsigned)i width:(CGFloat)stripWidth;
-(void)showSelection:(BOOL)selected;
-(void)prepareControls;
-(void)syncMix;
-(void)syncArm;
-(void)syncSource;
-(void)syncSends;
-(void)animateMix:(Timing)timing;
-(void)showName:(NSString*)name;
@end
@interface TrackStrip (Automation)
-(void)syncAutomation;
-(NSDictionary*)automationTarget;
-(void)moveAutomation;
-(void)revealAutomation:(NSMenuItem*)item;
@end
static NSMenu *revealMenu(TrackStrip *strip,NSDictionary *target);
static NSRect trackNameFace(bool arranged){
 return NSMakeRect(8,5,arranged?116:94,22);
}
static NSMenu *trackMenu(NSString *key);
static NSString *const inputNames[]={@"MIDI",@"External Stereo",@"Input 1",@"Input 2",@"Resampling"};
static NSString *const inputSymbols[]={@"",@"In",@"1",@"2",@"Σ"};
static NSString *const monitorNames[]={@"Auto",@"In",@"Off"};
@implementation TrackStrip
-(NSMenu*)menuForEvent:(NSEvent*)event{return _selectKey.contextMenu();}
-(instancetype)initWithIndex:(unsigned)i width:(CGFloat)stripWidth{
 using namespace Layout;
 if(!(self=[super initWithFrame:NSMakeRect(0,i*row,stripWidth,row)]))return nil;
 self.autoresizingMask=NSViewWidthSizable;
 self.wantsLayer=YES;
 auto t=engine.project.tracks[i];
 _selectKey=keyFace(self,RelayKey::Track,t[@"name"],trackNameFace(false),@selector(selectRow:),i);
 NSString *key=t[@"id"];
 _selectKey.contextMenu=^{return trackMenu(key);};
 [self showName:t[@"name"]];
 _meter=[[Monitor alloc]initWithFrame:NSMakeRect(sidebar-13,6,7,row-12)];
 _meter.wantsLayer=YES;_meter.index=i;[self addSubview:_meter];
 _wave=[[ClipLane alloc]initWithFrame:NSMakeRect(sidebar,0,stripWidth-sidebar,row)];
 _wave.autoresizingMask=NSViewWidthSizable;
 _wave.index=i;
 _wave.wantsLayer=YES;[self addSubview:_wave];
 return self;
}
// Keep each lane and selection key addressable for keyboard navigation.
// Materialize the heavier mixer controls once, on first exposure.
-(void)prepareControls{
 if(_source||_wave.index>=engine.voices.size())return;
 using namespace Layout;
 unsigned i=_wave.index;
 auto &v=*engine.voices[i];
 // AppKit registers tooltip regions eagerly. Bind them with the rest
 // of the controls when the strip is first exposed.
 _meter.toolTip=@"Stereo peak after level and pan, dBFS";
 _selectKey.toolTip=_selectKey.title;
 _source=cap(self,@"",NSMakeRect(102,3,24,26),@selector(play:),i);
 _source.contextMenu=_selectKey.contextMenu;
 for(int j=0;j<2;j++){
  auto slider=[[AutomationFader alloc]initWithFrame:mixerFace(j) pan:j];
  _faders[j]=slider;slider.tag=2*i+j;
  slider.target=NSApp.delegate;slider.action=@selector(slide:);
  slider.toolTip=j?@"Pan":@"Level (dB)";
  slider.accessibilityLabel=slider.toolTip;
  [self addSubview:slider];
  auto b=keyFace(self,j?RelayKey::Solo:RelayKey::Mute,j?@"S":@"M",NSMakeRect(126+j*22,6,20,20),@selector(toggle:),2*i+j);
  b.toolTip=j?@"Solo":@"Mute";b.accessibilityLabel=b.toolTip;
  if(!j){
   __weak TrackStrip *strip=self;
   b.contextMenu=^{return revealMenu(strip,@{@"kind":@"mute"});};
  }
  _flags[j]=b;
 }
 if(!v.isReturn){
  _arm=keyFace(self,RelayKey::Arm,@"Arm",NSMakeRect(170,6,20,20),@selector(armTrack:),i);
  _arm.accessibilityLabel=[@"Arm " stringByAppendingString:_selectKey.title];
  [self syncArm];
 }
 [self syncMix];
 if(automationMode)[self syncAutomation];
}
-(void)syncArm{
 if(!_arm)return;
 [self syncSource];
 BOOL enabled=!recording;
 if(_arm.enabled!=enabled)_arm.enabled=enabled;
 BOOL armed=trackArmed(_wave.index);
 if(_arm.state!=armed)_arm.state=armed;
}
-(void)syncSends{
 if(!_source)return;
 NSDictionary *track=engine.project.tracks[_wave.index];
 for(unsigned j=0;j<2;j++){
  NSDictionary *bus=sendColumn(j);
  NSString *key=bus[@"id"];
  if(!key||[key isEqual:track[@"id"]]){
   [_sends[j] removeFromSuperview];_sends[j]=nil;continue;
  }
  if(!_sends[j]){
   auto slider=[[AutomationFader alloc]initWithFrame:mixerFace(2+j) pan:NO];
   slider.minValue=0;slider.maxValue=100;
   slider.target=self;slider.action=@selector(adjustSend:);
   _sends[j]=slider;[self addSubview:slider];
  }
  auto slider=_sends[j];
  slider.hidden=automationMode;slider.sendTarget=key;
  slider.toolTip=[@"Send to " stringByAppendingString:bus[@"name"]];
  slider.accessibilityLabel=slider.toolTip;
  double percent=100*[track[@"sends"][key] doubleValue];
  slider.doubleValue=percent;
  slider.readout=!percent?@"–":percent==round(percent)?[NSString stringWithFormat:@"%.0f%%",percent]:
   [NSString stringWithFormat:@"%.1f%%",percent];
 }
}
-(void)showName:(NSString*)name{
 if(![_selectKey.title isEqual:name])_selectKey.title=name;
 if(_arm)_arm.accessibilityLabel=[@"Arm " stringByAppendingString:name];
 if(_source)_selectKey.toolTip=name;
 _selectKey.accessibilityLabel=[@"Select " stringByAppendingString:name];
}
-(void)animateMix:(Timing)timing{
 if(!_source)return;
 double gain=_faders[0].doubleValue+_faders[0].visualOffset;
 double pan=_faders[1].doubleValue+_faders[1].visualOffset;
 cancelMotion(self);
 [self syncMix];
 if(!timing.length)return;
 double toGain=_faders[0].doubleValue,toPan=_faders[1].doubleValue;
 // Only the level indicator interpolates. AppKit, readouts and audio already
 // contain the actual mix value, even if a user interrupts this transition.
 auto display=^(double t){
  self->_faders[0].visualOffset=interpolate(gain-toGain,0,t);
  self->_faders[1].visualOffset=interpolate(pan-toPan,0,t);
 };
 display(0);
 transition(self,timing,display,^{display(1);});
}
-(void)syncSource{
 auto &v=*engine.voices[_wave.index];
 bool audio=v.route.feed!=AudioFeed::Midi;
 bool hidden=v.isReturn||v.midiOnly||(!audio&&v.regions.active!=0);
 if(_source.hidden!=hidden){
  _source.hidden=hidden;
  _selectKey.frame=NSInsetRect(trackNameFace(hidden),-2,-4);
 }
 _arm.toolTip=audio?@"Arm for audio recording · ⌘-click to arm multiple tracks":@"Arm for MIDI recording · ⌘-click to arm multiple tracks";
 _source.action=audio?@selector(showAudioInput:):@selector(play:);
 if(audio){
  _source.title=inputNames[unsigned(v.route.feed)];
  _source.compactTitle=inputSymbols[unsigned(v.route.feed)];
  NSString *status=v.route.external()&&!engine.deviceInput.available()?@" · Input disabled":@"";
  NSString *monitor=monitorNames[unsigned(v.route.monitor)];
  _source.toolTip=[NSString stringWithFormat:@"%@ · Monitor %@%@",_source.title,monitor,status];
  _source.contentTintColor=v.route.listens(v.armed)&&engine.deviceInput.available()?ink(RelayStyle::Accent):nil;
 }else{
  _source.toolTip=v.instrument.unit?@"Open instrument":@"Play the source once from the start of the arrangement";
  _source.title=v.instrument.unit?@"Editor":v.playing?@"Source on":@"Source off";
  _source.compactTitle=v.instrument.unit?@"AU":@"Src";
  _source.contentTintColor=v.playing?ink(RelayStyle::Accent):nil;
 }
 _source.accessibilityLabel=_source.toolTip;
}
-(void)syncMix{
 if(!_source)return; // An unexposed strip reads current values on first display.
 auto &v=*engine.voices[_wave.index];
 auto t=engine.project.tracks[_wave.index];
 _selectKey.needsDisplay=YES;
 _wave.toolTip=v.regions.active?@"Drag to move or trim · Shift-drag to select a range · Double-click to split · Command bypasses snap":@"Shift-drag to select across tracks · Add Command for free timing · Double-click to edit notes";
 [self syncSource];
 [self syncSends];
 for(int j=0;j<2;j++){
  double value=[t[j?@"pan":@"gain"] doubleValue];
  _faders[j].doubleValue=faderPosition(j,value);
  _faders[j].readout=mixReadout(j,value);
  _flags[j].state=[t[j?@"solo":@"mute"] boolValue];
 }
}
-(void)showSelection:(BOOL)selected{
 if(_selectKey.state!=selected&&hasMidi(engine.project.tracks[_wave.index][@"clip"]))
  _wave.needsDisplay=YES;
 _selectKey.state=selected;
 self.layer.backgroundColor=ink(selected?RelayStyle::Selected:Layout::casework).CGColor;
}
@end

// Non-overlay scroll bars can reduce the viewport by a few points.
// Always pin the channel strips to the ruler, including during momentum.
@interface TrackViewport:NSClipView
@end
@implementation TrackViewport
-(NSRect)constrainBoundsRect:(NSRect)proposed{
 NSRect result=[super constrainBoundsRect:proposed];
 result.origin.x=0;
 return result;
}
@end
static double arrangementLength(){
 auto end=songEnd();
 return end.tick?std::max(double(BeatClock::ppq),double(end.tick)):Timeline::span;
}
#include "LoopBrace.mm"
@interface Ruler:Canvas {
 BraceDrag brace;
 Playhead *cursor;
 double dragX,dragY,anchor,gestureZoom;
 Timeline dragStart;
 BOOL dragging,panned;
 uint64_t revision,endTick;
}
@property(nonatomic,readonly) CGFloat laneWidth;
@property(nonatomic) BOOL following;
@property(nonatomic) double first;
@property(nonatomic,readonly) double duration;
-(void)setViewport:(Timeline)view;
-(void)zoomControl:(NSButton*)button;
-(void)zoomStep:(NSInteger)step;
-(void)zoomGesture:(NSEvent*)event amount:(double)amount;
-(void)panPoints:(CGFloat)dx;
-(void)showTick:(double)now force:(BOOL)force;
@end
static Ruler *ruler;
static unsigned arrangementGrid(){
 return editGrid.ticks(ruler.duration,ruler.laneWidth);
}
static void seekArrangement(uint64_t frame){
 if(isRecording()){showIssue(@"Finish recording before seeking");return;}
 if(!engine.transport.seek(frame)){showIssue(@"Position outside seek range");return;}
 clipCue={};clearRange();
 BeatClock clock{rate,double(engine.transport.bpm())};
 [ruler showTick:clock.tick(frame) force:NO];
}
enum class Axis { undecided, horizontal, vertical };
@interface TrackList:NSScrollView {
 Axis gestureAxis;
}
@property(nonatomic,copy) NSArray<TrackStrip*> *rows;
-(void)prepareVisibleRows:(NSNotification*)note;
-(void)sizeDocument;
@end
static TrackList *scroll;
static void setArrangementGrid(ArrangementGrid next){
 editGrid=next;
 NSRect visible=scroll.documentVisibleRect;
 ruler.needsDisplay=YES;
 for(TrackStrip *row in scroll.rows){
  if(NSIntersectsRect(visible,row.frame))row.wave.needsDisplay=YES;
  else row.wave.pendingDisplay=YES;
 }
}
static void refreshStreamDetail(){
 static uint64_t seen=0;
 auto current=StreamWaveform::revision();
 if(current==seen)return;
 seen=current;
 NSRect visible=scroll.documentVisibleRect;
 for(TrackStrip *row in scroll.rows){
  ClipLane *lane=row.wave;
  if(!engine.voices[lane.index]->regions.streamed()||[lane contentIsCurrent])continue;
  lane.pendingDisplay=!NSIntersectsRect(visible,row.frame);
  if(!lane.pendingDisplay)lane.needsDisplay=YES;
 }
}
static void bindSendColumns(){
 NSMutableArray *columns=[NSMutableArray array];
 for(NSDictionary *track in engine.project.tracks)
  if([track[@"kind"] isEqual:@"return"])[columns addObject:@{@"id":track[@"id"],@"name":track[@"name"]}];
 returnColumns=columns;
 if(firstSend>=columns.count)firstSend=0;
 nextSends.hidden=automationMode||columns.count<=2;
 ruler.needsDisplay=YES;
 for(TrackStrip *strip in scroll.rows)[strip syncSends];
}
@implementation TrackList
-(void)magnifyWithEvent:(NSEvent*)event{[ruler magnifyWithEvent:event];}
-(instancetype)initWithFrame:(NSRect)frame{
 if(!(self=[super initWithFrame:frame]))return nil;
 self.contentView=[[TrackViewport alloc]initWithFrame:self.bounds];
 self.contentView.postsBoundsChangedNotifications=YES;
 [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(prepareVisibleRows:)
    name:NSViewBoundsDidChangeNotification object:self.contentView];
 return self;
}
-(void)sizeDocument{
 NSSize size=self.contentSize;
 size.height=Layout::documentHeight(size.height,self.rows.count);
 [self.documentView setFrameSize:size];
 [self prepareVisibleRows:nil];
}
-(void)prepareVisibleRows:(NSNotification*)note{
 NSRect visible=self.documentVisibleRect;
 for(TrackStrip *strip in self.rows)
  if(NSIntersectsRect(visible,strip.frame)){
   [strip prepareControls];
   if(strip.wave.pendingDisplay){
    strip.wave.pendingDisplay=NO;
    strip.wave.needsDisplay=YES;
   }
  }
}
-(void)scrollWheel:(NSEvent*)event{
 CGFloat dx=event.scrollingDeltaX,dy=event.scrollingDeltaY;
 if(event.modifierFlags&NSEventModifierFlagOption){
  [ruler zoomGesture:event amount:dy*(event.hasPreciseScrollingDeltas?.012:.25)];
  return;
 }
 if(!event.hasPreciseScrollingDeltas){dx*=32;dy*=32;}
 if((event.modifierFlags&NSEventModifierFlagShift)&&dx==0){dx=dy;dy=0;}
 // Keep a trackpad gesture and its momentum on the same axis.
 if(event.phase==NSEventPhaseBegan||(!event.phase&&!event.momentumPhase))
  gestureAxis=Axis::undecided;
 if(!dx&&!dy)return;
 if(gestureAxis==Axis::undecided)
  gestureAxis=std::abs(dx)>std::abs(dy)?Axis::horizontal:Axis::vertical;
 if(gestureAxis==Axis::horizontal){
  [ruler panPoints:-dx];
 }else if(dy){
  cancelMotion(ruler);
  NSClipView *clip=self.contentView;
  NSRect next=NSOffsetRect(clip.bounds,0,-dy);
  [clip scrollToPoint:[clip constrainBoundsRect:next].origin];
  [self reflectScrolledClipView:clip];
 }
}
@end

@implementation Ruler
-(CGFloat)laneWidth{return NSWidth(self.bounds)-Layout::sidebar;}
-(instancetype)initWithFrame:(NSRect)frame{
 if((self=[super initWithFrame:frame])){_duration=Timeline::span;revision=UINT64_MAX;}
 return self;
}
-(void)setViewport:(Timeline)view{
 if(view.first==_first&&view.duration==_duration)return;
 _first=view.first;_duration=view.duration;
 self.needsDisplay=YES;
 [self showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
}
-(void)setFirst:(double)tick{[self setViewport:Timeline{std::max(0.,tick),_duration}];}
-(void)panPoints:(CGFloat)dx{
 cancelMotion(self);self.following=NO;
 self.first=_first+dx*_duration/self.laneWidth;
}
-(double)maximumDuration{return std::max(256.*BeatClock::bar,arrangementLength());}
-(void)zoomControl:(NSButton*)button{[self zoomStep:button.tag];}
-(void)zoomStep:(NSInteger)step{
 cancelMotion(self);self.following=NO;
 if(!step){[self setViewport:Timeline{0,arrangementLength()}];return;}
 Timeline view{_first,_duration};
 [self setViewport:view.zoom(step>0?2.:.5,.5,[self maximumDuration])];
}
-(void)zoomGesture:(NSEvent*)event amount:(double)amount{
 cancelMotion(self);self.following=NO;
 if(event.phase==NSEventPhaseBegan)gestureZoom=0;
 gestureZoom+=amount;
 // Step the raster scale so tiny gesture deltas do not rebuild every waveform.
 if(std::abs(gestureZoom)<.125)return;
 double x=[self convertPoint:event.locationInWindow fromView:nil].x;
 double where=std::clamp((x-Layout::sidebar)/self.laneWidth,0.,1.);
 Timeline view{_first,_duration};
 [self setViewport:view.zoom(exp2(gestureZoom),where,[self maximumDuration])];
 gestureZoom=0;
}
-(void)magnifyWithEvent:(NSEvent*)event{[self zoomGesture:event amount:event.magnification*2];}
-(void)scrollWheel:(NSEvent*)event{[scroll scrollWheel:event];}
-(void)mouseDown:(NSEvent*)event{
 auto point=[self convertPoint:event.locationInWindow fromView:nil];
 brace.original=nil;
 panned=NO;dragX=point.x;dragY=point.y;
 anchor=(dragX-Layout::sidebar)/self.laneWidth;
 dragging=anchor>=0&&anchor<1;
 if(dragging){cancelMotion(self);self.following=NO;}
 dragStart={_first,_duration};
 if(dragging&&point.y<8){
  dragging=NO;
  brace.begin(point.x-Layout::sidebar,dragStart,self.laneWidth);
  return;
 }
 if(dragging&&event.clickCount==2){
  dragging=NO;
  self.first=displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick()-_duration/2;
 }
}
-(void)mouseDragged:(NSEvent*)event{
 if(brace.original){
  brace.update([self convertPoint:event.locationInWindow fromView:nil].x-Layout::sidebar,dragStart,event.modifierFlags,self.laneWidth);
  self.needsDisplay=YES;
  return;
 }
 if(!dragging)return;
 auto point=[self convertPoint:event.locationInWindow fromView:nil];
 if(!panned&&hypot(point.x-dragX,point.y-dragY)<3)return;
 panned=YES;
 double steps=round((point.y-dragY)/12);
 auto view=dragStart.zoom(exp2(steps/4),anchor,[self maximumDuration]);
 view.first=std::max(0.,view.first+(dragX-point.x)*view.duration/self.laneWidth);
 [self setViewport:view];
}
-(void)mouseUp:(NSEvent*)event{
 if(brace.original){
  [self mouseDragged:event];
  brace.finish();
  self.needsDisplay=YES;
  return;
 }
 if(!dragging)return;
 dragging=NO;
 auto p=[self convertPoint:event.locationInWindow fromView:nil];
 if(panned||hypot(p.x-dragX,p.y-dragY)>=3)return;
 double tick=dragStart.first+anchor*dragStart.duration;
 BeatClock clock{rate,double(engine.transport.bpm())};
 unsigned grid=snapGrid(event.modifierFlags);
 uint64_t frame=grid?clock.frame(std::llround(tick/grid)*grid):std::llround(tick*clock.framesPerTick());
 seekArrangement(frame);
}
-(void)drawRect:(NSRect)rect{
 using namespace Layout;
 if(automationMode)type(@"Automated parameter",10,5,muted);
 else for(unsigned j=0;j<4;j++){
  NSString *name=j==0?@"Gain":j==1?@"Pan":sendColumn(j-2)[@"name"];
  NSRect box=mixerFace(j);box.origin.y=1;
  RelayStyle::text(name,box,11,muted);
 }
 CGFloat lane=self.laneWidth;
 NSRectClip(NSMakeRect(sidebar,0,lane,NSHeight(self.bounds)));
 Timeline view{_first,_duration};
 drawArrangementGrid(view,NSMakeRect(sidebar,18,lane,4),std::max(1.,self.window.backingScaleFactor));
 double step=view.division();
 for(double tick=floor(_first/step)*step;tick<_first+_duration;tick+=step){
  CGFloat x=sidebar+lane*view.fraction(tick);
  fill(NSMakeRect(x,9,1,12),RelayStyle::Rail);
  unsigned bar=unsigned(tick/BeatClock::bar)+1;
  unsigned beat=unsigned(tick/BeatClock::ppq)%4+1;
  unsigned part=unsigned(tick*4/BeatClock::ppq)%4+1;
  NSString *label=step>=BeatClock::bar?[NSString stringWithFormat:@"%u",bar]:
    step>=BeatClock::ppq?[NSString stringWithFormat:@"%u.%u",bar,beat]:
    [NSString stringWithFormat:@"%u.%u.%u",bar,beat,part];
  type(label,x+5,6,muted);
 }
 brace.draw(view,lane);
 drawRangeRuler(view,lane);
 if(endTick&&endTick>=_first&&endTick<=_first+_duration){
  // Face inward so the cap stays visible at the right edge after Fit.
  CGFloat x=sidebar+lane*view.fraction(endTick),y=NSHeight(self.bounds);
  fill(NSMakeRect(x-1,y-8,1,8),graphite);
  fill(NSMakeRect(x-6,y-2,5,2),graphite);
 }
}
-(void)showTick:(double)now force:(BOOL)force{
 using namespace Layout;
 if(followKey.state!=_following)followKey.state=_following;
 if(!cursor)cursor=playhead(self.superview,top-2,NSHeight(scroll.frame)+2,RelayStyle::Accent);
 if(NSHeight(cursor.frame)!=NSHeight(scroll.frame)+2)
  [cursor setFrameSize:NSMakeSize(1,NSHeight(scroll.frame)+2)];
 if(_following){
  double next=std::max(0.,now-_duration/2);
  if(next!=_first){_first=next;self.needsDisplay=YES;force=YES;}
 }
 if(revision!=documentRevision||force){
  if(revision!=documentRevision){
   revision=documentRevision;
   auto next=songEnd().tick;
   if(next!=endTick){endTick=next;self.needsDisplay=YES;}
  }
  bool solo=anySolo(engine.voices);
  NSRect visible=scroll.documentVisibleRect;
  for(TrackStrip *strip in scroll.rows){
   ClipLane *wave=strip.wave;
   wave.quiet=quietLane(*engine.voices[wave.index],solo);
   bool moved=wave.first!=_first||wave.duration!=_duration;
   wave.first=_first;wave.duration=_duration;
   [wave syncRange];
   if(automationMode&&moved)[strip moveAutomation];
   if(moved||![wave pageIsCurrent]){
    wave.pendingDisplay=!NSIntersectsRect(visible,strip.frame);
    if(!wave.pendingDisplay)wave.needsDisplay=YES;
   }
  }
 }
 CGFloat lane=self.laneWidth;
 double x=lane*Timeline{_first,_duration}.fraction(now);
 moveLine(cursor,engine.voices.size()&&x>=0&&x<=lane-2?sidebar+x:-1);
}
@end
