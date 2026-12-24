#import "RelayControls.h"
#include <algorithm>

namespace RelayStyle {
NSColor *ink(unsigned rgb){
 return [NSColor colorWithSRGBRed:(rgb>>16)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}
void text(NSString *string,NSRect rect,CGFloat size,unsigned color,bool mono,
          NSFontWeight weight,NSTextAlignment align,CGFloat tracking){
 if(!string.length||NSIsEmptyRect(rect))return;
 NSFont *font=mono?[NSFont monospacedSystemFontOfSize:size weight:weight]:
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
 fill(rect,0x282b25,3);
 text(value,rect,17,0xedeedf,true,NSFontWeightRegular,NSTextAlignmentCenter,1);
}
void meter(NSRect rect,double left,double right){
 const CGFloat gap=2;
 rect.size.height=(rect.size.height-gap)/2;
 for(double value:{left,right}){
  [ink(0xbab9b0)setFill];NSRectFill(rect);
  NSRect level=rect;
  level.size.width*=std::clamp(value,0.,1.);
  if(level.size.width>0){
   [ink(value>=1?0xad3c0a:0x343630)setFill];NSRectFill(level);
  }
  rect.origin.y+=rect.size.height+gap;
 }
}
static void keyFace(NSRect r,bool large,bool pressed,bool solo){
 CGFloat radius=large?5:4;
 auto path=shape(r,radius);
 [NSGraphicsContext saveGraphicsState];
 if(pressed){
  fill(NSOffsetRect(r,0,large?1:0),0xf6f5ee,radius);
  fill(r,solo?0xac400e:large?0x343530:0x33342f,radius);
  [path addClip];
  auto shade=[[NSGradient alloc]initWithStartingColor:[NSColor colorWithWhite:0 alpha:.34]
                                         endingColor:NSColor.clearColor];
  [shade drawInRect:NSMakeRect(r.origin.x,r.origin.y,r.size.width,large?5:3) angle:90];
 }else{
  auto shadow=[NSShadow new];
  shadow.shadowColor=[NSColor colorWithWhite:0 alpha:large?.20:.13];
  shadow.shadowBlurRadius=large?4:3;
  shadow.shadowOffset=NSMakeSize(0,-1);
  [shadow set];
  fill(NSOffsetRect(r,0,large?2:1),large?0xa6a599:0xa09e96,radius);
  [NSGraphicsContext restoreGraphicsState];
  [NSGraphicsContext saveGraphicsState];
  auto gradient=[[NSGradient alloc]initWithStartingColor:ink(large?0xfaf9f5:0xf9f8f3)
                                           endingColor:ink(large?0xe4e1d8:0xe8e5dc)];
  [gradient drawInBezierPath:path angle:90];
  [path addClip];
  if(large)fill(NSMakeRect(r.origin.x,r.origin.y,r.size.width,1),0xffffff);
 }
 [NSGraphicsContext restoreGraphicsState];
}
}
using namespace RelayStyle;

static bool isTransport(RelayKey role){
 return role==RelayKey::Play||role==RelayKey::Pause||role==RelayKey::Stop;
}

// The transport is a group of commands. Only the transport model selects
// a key. Retain native keyboard and accessibility actions without toggling.
@interface RelayKeyCell:NSButtonCell
@end
@implementation RelayKeyCell
-(NSInteger)nextState{
 RelayButton *button=(RelayButton*)self.controlView;
 return button&&isTransport(button.role)?self.state:[super nextState];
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
-(NSView*)hitTest:(NSPoint)point{
 // Transparent margins must never steal a neighboring key press.
 return NSPointInRect(point,NSInsetRect(self.frame,2,4))?[super hitTest:point]:nil;
}
-(void)drawRect:(NSRect)dirty{
 auto r=NSInsetRect(self.bounds,2,4);
 bool transport=isTransport(_role);
 bool on=(!transport&&self.highlighted)||(_role!=RelayKey::Action&&self.state==NSControlStateValueOn);
 unsigned color=self.enabled?0x242521:0x88887e;
 if(_role==RelayKey::Track){
  NSRect badge=NSMakeRect(r.origin.x,NSMidY(r)-10.5,25,21);
  fill(badge,0xb1b0a8,3);
  fill(NSInsetRect(badge,1,1),on?0x242521:0xd9d7cd,2);
  text(_trackNumber?:@"",NSOffsetRect(badge,0,-.5),11,on?0xe8e6de:0x585953,true,NSFontWeightSemibold);
  text(self.title,NSMakeRect(r.origin.x+31,r.origin.y-.5,r.size.width-31,r.size.height),
       13,color,false,NSFontWeightSemibold,NSTextAlignmentLeft,-.15);
  return;
 }
 if(_role==RelayKey::Mode){
  if(on)fill(r,0x242521,3);
  text(self.title,r,12,on?0xd9d7cd:color,false,NSFontWeightMedium);
  return;
 }
 keyFace(r,transport,on,_role==RelayKey::Solo);
 if(!transport){
  bool mix=_role==RelayKey::Mute||_role==RelayKey::Solo;
  text(self.title,r,12,on?0xffffff:color,mix,mix?NSFontWeightSemibold:NSFontWeightMedium);
  return;
 }
 [ink(on?0xd9d7cd:0x585953)setFill];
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
-(CGFloat)knobThickness{return _pan?11:10;}
-(NSRect)knobRectFlipped:(BOOL)flipped{
 auto bounds=self.controlView.bounds;
 double fraction=(self.doubleValue+((RelayFader*)self.controlView).visualOffset-self.minValue)/(self.maxValue-self.minValue);
 CGFloat width=self.knobThickness;
 return NSMakeRect(round(fraction*(NSWidth(bounds)-width)),0,width,NSHeight(bounds));
}
-(void)drawBarInside:(NSRect)rect flipped:(BOOL)flipped{
 auto b=self.controlView.bounds;
 NSRect rail=NSMakeRect(0,NSMidY(b)-1.5,NSWidth(b),3);
 fill(NSOffsetRect(rail,0,1),0xf5f4ee,1.5);
 fill(rail,0xaaa99f,1.5);
 if(_pan)fill(NSMakeRect(NSMidX(b)-1,NSMinY(rail),2,3),0x393a35);
}
-(void)drawKnob:(NSRect)rect{
 CGFloat w=self.knobThickness,h=_pan?11:16,r=_pan?5.5:2;
 auto b=self.controlView.bounds;
 auto knob=NSMakeRect(NSMidX(rect)-w/2,NSMidY(b)-h/2-(_pan?.5:0),w,h);
 fill(knob,0x262621,r);
 fill(NSInsetRect(knob,1,1),_pan?0xf7f5ed:0x33342f,r-1);
}
@end
@implementation RelayFader
-(void)setVisualOffset:(double)value{
 if(value==_visualOffset)return;
 _visualOffset=value;self.needsDisplay=YES;
}
+(Class)cellClass{return RelayFaderCell.class;}
-(instancetype)initWithFrame:(NSRect)frame pan:(BOOL)pan{
 if(!(self=[super initWithFrame:frame]))return nil;
 ((RelayFaderCell*)self.cell).pan=pan;
 self.minValue=pan?-100:-60;self.maxValue=pan?100:0;
 self.continuous=YES;self.accessibilityLabel=pan?@"Pan":@"Gain in decibels";
 return self;
}
@end
