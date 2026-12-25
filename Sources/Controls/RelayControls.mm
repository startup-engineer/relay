#import "RelayControls.h"
#include <algorithm>
#include <atomic>
#import <CoreText/CoreText.h>

namespace RelayStyle {
static std::atomic<bool> night{false};
void setDark(bool dark){night.store(dark);}
bool dark(){return night.load();}
// Resolve only the bundled face. Process-wide font registration stalls the
// first window and is unnecessary for fonts passed directly to AppKit.
struct PlexFace {
 NSFontDescriptor *descriptor;
 // AppKit and background lane preparation share immutable sized fonts.
 NSCache<NSNumber *,NSFont *> *sizes=[NSCache new];
 explicit PlexFace(NSString *name){
  NSURL *url=[NSBundle.mainBundle URLForResource:name withExtension:@"ttf" subdirectory:@"Fonts"];
  if(!url)url=[NSURL fileURLWithPath:[NSString stringWithFormat:@"Resources/Fonts/%@.ttf",name]];
  NSArray *faces=CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url));
  descriptor=faces.firstObject;
 }
 NSFont *at(CGFloat size) const {
  NSNumber *key=@(size);
  NSFont *font=[sizes objectForKey:key];
  if(!font&&descriptor){
   font=CFBridgingRelease(CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)descriptor,size,nullptr));
   if(font)[sizes setObject:font forKey:key];
  }
  return font?:[NSFont monospacedSystemFontOfSize:size weight:NSFontWeightMedium];
 }
};
NSFont *plex(CGFloat size,bool bold){
 static const PlexFace medium(@"IBMPlexMono-Medium"),semibold(@"IBMPlexMono-SemiBold");
 return (bold?semibold:medium).at(size);
}
NSColor *ink(unsigned rgb){
 static constexpr unsigned colors[][2]={
  {0xfafaf9,0x1c1d20},{0xf3f3f4,0x151619},{0xe4e6e8,0x303136},
  {0x222427,0xeeeff1},{0x62666b,0xb3b5bd},{0xdcdde0,0x38393e},
  {0xc6c9cc,0x52545a},{0xee602d,0xff794b},{0x464c54,0xd4d7df},{0xd9dde1,0x373940}
 };
 if(rgb>=Surface&&rgb<=Slice)rgb=colors[rgb-Surface][dark()];
 return [NSColor colorWithSRGBRed:(rgb>>16)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}
void text(NSString *string,NSRect rect,CGFloat size,unsigned color,bool mono,
          NSFontWeight weight,NSTextAlignment align,CGFloat tracking){
 if(!string.length||NSIsEmptyRect(rect))return;
 NSFont *font=mono?plex(size,weight>=NSFontWeightSemibold):
                [NSFont systemFontOfSize:size weight:weight];
 auto paragraph=[NSMutableParagraphStyle new];
 paragraph.alignment=align;
 paragraph.lineBreakMode=NSLineBreakByTruncatingTail;
 // A missing drawing attribute must fall back to AppKit's default. A
 // dictionary literal would raise an exception for a nil value during display.
 NSMutableDictionary<NSAttributedStringKey,id> *attrs=[NSMutableDictionary dictionaryWithCapacity:4];
 attrs[NSFontAttributeName]=font?:[NSFont systemFontOfSize:size];
 attrs[NSForegroundColorAttributeName]=ink(color)?:NSColor.labelColor;
 attrs[NSParagraphStyleAttributeName]=paragraph;
 attrs[NSKernAttributeName]=@(tracking);
 CGFloat h=[string sizeWithAttributes:attrs].height;
 rect.origin.y=round(NSMidY(rect)-h/2);
 rect.size.height=h;
 [string drawInRect:rect withAttributes:attrs];
}
static NSBezierPath *shape(NSRect r,CGFloat radius){
 return [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
}
static void fill(NSRect rect,unsigned color,CGFloat radius=0){
 [ink(color)setFill];[shape(rect,radius) fill];
}
void counter(NSString *value,NSRect rect){
 text(value,rect,16,Text,true,NSFontWeightRegular,NSTextAlignmentCenter,-.45);
}
void meter(NSRect rect,double left,double right){
 bool vertical=NSHeight(rect)>NSWidth(rect);
 if(vertical)rect.size.width=(rect.size.width-1)/2;
 else rect.size.height=(rect.size.height-2)/2;
 for(double value:{left,right}){
  [ink(Rule)setFill];NSRectFill(rect);
  NSRect level=rect;
  double amount=std::clamp(value,0.,1.);
  if(vertical){
   level.size.height*=amount;
   level.origin.y=NSMaxY(rect)-level.size.height;
   rect.origin.x+=rect.size.width+1;
  }else{
   level.size.width*=amount;
   rect.origin.y+=rect.size.height+2;
  }
  [ink(value>=1?0xcd403c:vertical?(dark()?0x66d4c3:0x00786e):Secondary)setFill];
  NSRectFill(level);
 }
}
}
using namespace RelayStyle;

static bool isTransport(RelayKey role){
 return role==RelayKey::Record||role==RelayKey::Play||role==RelayKey::Pause||role==RelayKey::Stop;
}

// The transport is a group of commands. Only the transport model selects
// a key. Retain native keyboard and accessibility actions without toggling.
@interface RelayKeyCell:NSButtonCell
@end
@implementation RelayKeyCell
-(NSInteger)nextState{
 RelayButton *button=(RelayButton*)self.controlView;
 return button&&(isTransport(button.role)||button.role==RelayKey::Arm||button.role==RelayKey::Overdub)?self.state:[super nextState];
}
@end

@implementation RelayButton
+(Class)cellClass{return RelayKeyCell.class;}
-(instancetype)initWithFace:(NSRect)face role:(RelayKey)role title:(NSString*)title{
 if(!(self=[super initWithFrame:NSInsetRect(face,-2,-4)]))return nil;
 _role=role;
 [self setButtonType:role==RelayKey::Action?NSButtonTypeMomentaryPushIn:NSButtonTypeToggle];
 self.bordered=NO;
 self.title=title;
 self.accessibilityLabel=role==RelayKey::Mute?@"Mute":role==RelayKey::Solo?@"Solo":title;
 return self;
}
-(BOOL)isFlipped{return YES;}
-(NSMenu*)menuForEvent:(NSEvent*)event{return _contextMenu?_contextMenu():[super menuForEvent:event];}
-(NSView*)hitTest:(NSPoint)point{
 // Transparent margins must never steal a neighboring key press.
 return NSPointInRect(point,NSInsetRect(self.frame,2,4))?[super hitTest:point]:nil;
}
-(void)drawRect:(NSRect)dirty{
 auto r=NSInsetRect(self.bounds,2,4);
 bool transport=isTransport(_role);
 bool on=(!transport&&self.highlighted)||(_role!=RelayKey::Action&&self.state==NSControlStateValueOn);
 unsigned color=self.enabled?Text:Secondary;
 if(_role==RelayKey::Overdub){
  fill(r,on?Text:Rule,NSHeight(r)/2);
  [ink(on?Surface:color)setFill];
  NSRectFill(NSMakeRect(NSMidX(r)-6,NSMidY(r)-1,12,2));
  NSRectFill(NSMakeRect(NSMidX(r)-1,NSMidY(r)-6,2,12));
  return;
 }
 if(_role==RelayKey::Arm||_role==RelayKey::Record){
  const bool strip=_role==RelayKey::Arm;
  unsigned red=dark()?0xff6661:0xc63b39;
  if(strip)fill(r,on?red:Rule,on?4:2);
  else if(on)fill(r,red,NSHeight(r)/2);
  CGFloat radius=strip?4:8;
  [ink(on?Surface:strip?Secondary:red)setFill];
  [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(r)-radius,NSMidY(r)-radius,2*radius,2*radius)]fill];
  return;
 }
 if(_role==RelayKey::Track){
  text(self.title,r,12,color,true,NSFontWeightMedium,NSTextAlignmentLeft,-.35);
  return;
 }
 if(!transport){
  bool mix=_role==RelayKey::Mute||_role==RelayKey::Solo;
  if(on){
   fill(r,mix?(_role==RelayKey::Mute?0xc63b39:0xf4c34d):Selected,4);
   if(mix)color=_role==RelayKey::Mute?0xffffff:0x382803;
  }else if(mix){fill(r,Rule,2);color=Text;}
  if(_compactTitle&&self.contentTintColor)color=Accent;
  text(_compactTitle?:self.title,r,mix||_compactTitle?11:12,color,false,mix?NSFontWeightSemibold:NSFontWeightMedium);
  return;
 }
 if(_role!=RelayKey::Stop){fill(r,Text,NSHeight(r)/2);color=Surface;}
 [ink(color)setFill];
 CGFloat x=NSMidX(r)-9,y=NSMidY(r)-9;
 if(_role==RelayKey::Play){
  auto p=[NSBezierPath bezierPath];
  [p moveToPoint:NSMakePoint(x+3.6,y+.9)];[p lineToPoint:NSMakePoint(x+17.1,y+9)];
  [p lineToPoint:NSMakePoint(x+3.6,y+17.1)];[p closePath];[p fill];
 }else if(_role==RelayKey::Pause){
  for(double offset:{2.7,10.8})NSRectFill(NSMakeRect(x+offset,y+1.8,4.5,14.4));
 }else NSRectFill(NSMakeRect(x+1.8,y+1.8,14.4,14.4));
}
@end

@interface RelayFaderCell:NSSliderCell
@property BOOL pan;
@end
@implementation RelayFaderCell
-(CGFloat)knobThickness{return 3;}
-(NSRect)knobRectFlipped:(BOOL)flipped{
 auto slider=(RelayFader*)self.controlView;
 double f=(self.doubleValue+slider.visualOffset-self.minValue)/(self.maxValue-self.minValue);
 return NSMakeRect(round(f*(NSWidth(slider.bounds)-3)),0,3,NSHeight(slider.bounds));
}
-(void)drawBarInside:(NSRect)rect flipped:(BOOL)flipped{
 auto b=self.controlView.bounds;
 double y=_pan?NSMaxY(b)-4:NSMidY(b)-1;
 fill(NSMakeRect(0,y,NSWidth(b),2),Rail);
 if(_pan){
  double x=NSMidX([self knobRectFlipped:flipped]);
  fill(NSMakeRect(std::min(x,NSMidX(b)),y,std::max(1.,fabs(x-NSMidX(b))),2),Text);
 }
}
-(void)drawKnob:(NSRect)rect{
 if(!_pan)fill(NSMakeRect(NSMidX(rect)-1.5,NSMidY(self.controlView.bounds)-8,3,16),Text);
}
@end
@implementation RelayFader
-(void)drawRect:(NSRect)dirty{
 if(!_readout){[super drawRect:dirty];return;}
 NSRect box=self.bounds;
 bool pan=((RelayFaderCell*)self.cell).pan;
 unsigned color=_sendTarget&&self.doubleValue>0?(dark()?0x66d4c3:0x00786e):Text;
 fill(box,CanvasFill,2);
 double width=NSWidth(box);
 double x=width*std::clamp((self.doubleValue+_visualOffset-self.minValue)/(self.maxValue-self.minValue),0.,1.);
 double base=pan?width/2:0;
 CGFloat y=self.isFlipped?NSMaxY(box)-2:0;
 fill(NSMakeRect(0,y,width,2),Rule);
 fill(NSMakeRect(std::min(base,x),y,std::max(pan?1.:0.,fabs(x-base)),2),color);
 text(_readout,box,11,color,true);
}
-(void)setReadout:(NSString*)value{
 if([_readout isEqual:value])return;
 _readout=[value copy];self.needsDisplay=YES;
}
-(void)mouseDown:(NSEvent*)event{
 _editGesture=[NSObject new];
 @try{[self trackFader:event];}
 @finally{_editGesture=nil;}
}
-(void)trackFader:(NSEvent*)event{
 if(!_readout||!self.enabled){[super mouseDown:event];return;}
 if(event.clickCount==2){
  self.doubleValue=0;[self sendAction:self.action to:self.target];return;
 }
 NSPoint origin=event.locationInWindow;
 // Lock the first direction for the whole gesture so diagonal drift
 // cannot reverse an adjustment. Shift changes sensitivity incrementally.
 NSInteger axis=0;
 double position=self.doubleValue;
 while(self.window){
  NSEvent *next=[self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged|NSEventMaskLeftMouseUp];
  if(!next||next.type==NSEventTypeLeftMouseUp)break;
  NSPoint point=next.locationInWindow;
  double dx=point.x-origin.x,dy=point.y-origin.y;
  origin=point;
  if(!axis&&(dx||dy))axis=fabs(dx)>fabs(dy)?1:2;
  double delta=axis==1?dx:dy;
  double scale=(next.modifierFlags&NSEventModifierFlagShift)?.05:.5;
  position=std::clamp(position+delta*scale,self.minValue,self.maxValue);
  double value=((RelayFaderCell*)self.cell).pan?round(position):round(position*10)/10;
  if(value!=self.doubleValue){self.doubleValue=value;[self sendAction:self.action to:self.target];}
 }
}
-(void)setVisualOffset:(double)value{
 if(value==_visualOffset)return;
 _visualOffset=value;self.needsDisplay=YES;
}
+(Class)cellClass{return RelayFaderCell.class;}
-(instancetype)initWithFrame:(NSRect)frame pan:(BOOL)pan{
 if(!(self=[super initWithFrame:frame]))return nil;
 ((RelayFaderCell*)self.cell).pan=pan;
 self.minValue=pan?-50:-60;self.maxValue=pan?50:0;
 self.continuous=YES;self.accessibilityLabel=pan?@"Pan":@"Gain in decibels";
 return self;
}
@end
