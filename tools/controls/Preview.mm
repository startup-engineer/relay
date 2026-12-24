#import "RelayControls.h"
#import <AudioToolbox/AudioToolbox.h>
#include <cassert>
static void require(bool ok,NSString *reason){
 if(!ok)[NSException raise:@"Preview" format:@"%@",reason];
}
static void check(OSStatus result,NSString *operation){require(!result,operation);}
#include "../../Sources/Relay/SampleData.h"
#include "../../Sources/Relay/StereoPath.mm"
using namespace RelayStyle;

@interface Board:NSView
@end
@implementation Board
-(BOOL)isFlipped{return YES;}
-(void)drawRect:(NSRect)dirty{
 [ink(0xd9d7cd)setFill];NSRectFill(self.bounds);
 [[[NSGradient alloc]initWithStartingColor:ink(0xf2f0e9) endingColor:ink(0xdfddd4)]
   drawInRect:NSMakeRect(0,0,380,78) angle:90];
 counter(@"003.1.1",NSMakeRect(54,19,105,40));
 [ink(0xeeece4)setFill];NSRectFill(NSMakeRect(0,78,380,78));
 [ink(0xe8e6de)setFill];NSRectFill(NSMakeRect(0,312,380,78));
 for(int i:{1,4}){
  [ink(0xbdbbb1)setFill];NSRectFill(NSMakeRect(0,78*i,380,1));
 }
 for(int i=0;i<3;i++){
  CGFloat y=78+i*78;
  meter(NSMakeRect(17,y+52.5,136,10),i==0?.71:i==1?0:.82,i==0?.65:i==1?0:.77);
  text((@[@"−17.5",@"−∞",@"−14.0"])[i],NSMakeRect(158,y+47,43,20),11,0x242521,true,NSFontWeightRegular,NSTextAlignmentRight);
 }
 text(@"Sampler",NSMakeRect(17,312,100,78),14,0x242521,false,NSFontWeightSemibold,NSTextAlignmentLeft);
}
-(void)choose:(RelayButton*)sender{
 if(sender.role==RelayKey::Mute||sender.role==RelayKey::Solo)return;
 for(NSView *v in self.subviews)
  if([v isKindOfClass:RelayButton.class]&&v.tag==sender.tag)
   [(NSButton*)v setState:v==sender?NSControlStateValueOn:NSControlStateValueOff];
}
-(void)adjust:(RelayFader*)sender{
 auto field=(NSTextField*)[self viewWithTag:sender.tag+100];
 double v=sender.doubleValue;
 field.stringValue=sender.minValue==-60?[NSString stringWithFormat:@"%.1f",v]:
   fabs(v)<.5?@"C":[NSString stringWithFormat:@"%.0f %@",fabs(v),v<0?@"L":@"R"];
}
-(instancetype)initWithFrame:(NSRect)rect{
 if(!(self=[super initWithFrame:rect]))return nil;
 auto key=[&](RelayKey role,NSString *name,NSRect face,int group,bool active){
  auto b=[[RelayButton alloc]initWithFace:face role:role title:name];
  b.tag=group;b.target=self;b.action=@selector(choose:);b.state=active;
  [self addSubview:b];return b;
 };
 for(int i=0;i<3;i++){
  key((RelayKey[]){RelayKey::Play,RelayKey::Pause,RelayKey::Stop}[i],
      (@[@"Play",@"Pause",@"Stop"])[i],NSMakeRect(176+i*52,20.5,46,37),1,i==0);
  CGFloat y=78+78*i;
  auto track=key(RelayKey::Track,(@[@"Ting",@"All Night",@"Serum Bass"])[i],
                 NSMakeRect(17,y+15,124,27),2,i==0);
  track.trackNumber=[NSString stringWithFormat:@"%02d",i+1];
  key(RelayKey::Mute,@"M",NSMakeRect(144,y+16,26,25),3,i==1);
  key(RelayKey::Solo,@"S",NSMakeRect(175,y+16,26,25),3,i==2);
  for(int j=0;j<2;j++){
   auto slider=[[RelayFader alloc]initWithFrame:NSMakeRect(229,y+17.5+j*25,81,19) pan:j];
   slider.doubleValue=j?(double[]){0,-32,24}[i]:(double[]){-9,-3,-11}[i];
   slider.tag=10+2*i+j;slider.target=self;slider.action=@selector(adjust:);
   [self addSubview:slider];
   auto field=[NSTextField labelWithString:@""];
   field.tag=slider.tag+100;field.alignment=NSTextAlignmentRight;field.textColor=ink(0x242521);
   field.font=[NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
   field.frame=NSMakeRect(313,y+20+j*25,52,17);[self addSubview:field];[self adjust:slider];
  }
 }
 key(RelayKey::Mode,@"Full",NSMakeRect(209.5,336.5,42,30),4,true);
 key(RelayKey::Mode,@"Slice",NSMakeRect(253.5,336.5,47,30),4,false);
 key(RelayKey::Mode,@"Attack",NSMakeRect(302.5,336.5,60.5,30),4,false);
 return self;
}
@end

static void testControls(Board *board){
 auto find=[&](NSString *title){
  for(NSView *v in board.subviews){
   if([v isKindOfClass:RelayButton.class]&&[[(RelayButton*)v title] isEqual:title])
    return (RelayButton*)v;
  }
  return (RelayButton*)nil;
 };
 auto pause=find(@"Pause"),play=find(@"Play"),mute=find(@"M");
 assert(play.state&&!pause.state&&mute);
 [pause performClick:nil];assert(pause.state&&!play.state);
 [play performClick:nil];assert(play.state&&!pause.state);
 [mute performClick:nil];assert(mute.state);
 [mute performClick:nil];assert(!mute.state);
 for(NSView *v in board.subviews){
  if(![v isKindOfClass:RelayFader.class])continue;
  auto slider=(RelayFader*)v;
  auto cell=(NSSliderCell*)slider.cell;
  double old=slider.doubleValue;
  slider.doubleValue=slider.minValue;assert(NSMinX([cell knobRectFlipped:YES])==0);
  slider.doubleValue=slider.maxValue;assert(NSMaxX([cell knobRectFlipped:YES])==NSWidth(v.bounds));
  slider.doubleValue=old;
 }
 puts("PASS: radio selection, independent mute, gain and pan travel");
}

static void timeline(NSArray *tracks){
 auto samples=loadSamples(tracks,44100);
 [ink(0xe8e6de)setFill];NSRectFill(NSMakeRect(20,505,780,160));
 for(int i=0;i<2;i++){
  auto &sample=samples[i];
  int y=505+80*i;
  text(tracks[i][@"name"],NSMakeRect(34,y,105,80),13,0x242521,false,NSFontWeightSemibold,NSTextAlignmentLeft);
  int repeats=i?1:2;
  for(int j=0;j<repeats;j++){
   double start=144+656*j/repeats;
   NSRect box=NSMakeRect(start,y,656/repeats,80);
   [ink(j?0xe4e2d9:0xeeece4)setFill];NSRectFill(box);
   [ink(0x282b25)setStroke];
   [stereoPath(sample,{0,unsigned(sample.pcm.size()/2)},NSInsetRect(box,1,6),2) stroke];
   if(j){[ink(0x85857c)setFill];NSRectFill(NSMakeRect(start,y,1,80));}
  }
 }
 [[ink(0x242521)colorWithAlphaComponent:.12]setFill];
 for(int i=0;i<8;i++)NSRectFillUsingOperation(NSMakeRect(144+82*i,505,1,160),NSCompositingOperationSourceOver);
 [ink(0xb54817)setFill];NSRectFill(NSMakeRect(339,505,1.5,160));
}
int main(int argc,char **argv){@autoreleasepool{
 [NSApplication sharedApplication];
 auto ref=[[NSImage alloc]initWithContentsOfFile:@"build/reference.png"];
 require(ref!=nil,@"Missing reference");
 auto board=[[Board alloc]initWithFrame:NSMakeRect(0,0,380,390)];
 auto window=[[NSWindow alloc]initWithContentRect:board.bounds styleMask:NSWindowStyleMaskBorderless
                                         backing:NSBackingStoreBuffered defer:NO];
 window.contentView=board;
 window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
 testControls(board);
 // Exercise pressed and released action key redraws through AppKit.
 auto save=[[RelayButton alloc]initWithFace:NSMakeRect(4,4,60,25) role:RelayKey::Action title:@"Save"];
 [board addSubview:save];
 auto buffer=[save bitmapImageRepForCachingDisplayInRect:save.bounds];
 for(int i=0;i<256;i++){@autoreleasepool{
  [save highlight:i%2];
  [save cacheDisplayInRect:save.bounds toBitmapImageRep:buffer];
 }}
 [save removeFromSuperview];
 puts("PASS: 256 alternating Save key redraws");
 auto bitmap=[board bitmapImageRepForCachingDisplayInRect:board.bounds];
 [board cacheDisplayInRect:board.bounds toBitmapImageRep:bitmap];
 auto native=[[NSImage alloc]initWithSize:board.bounds.size];[native addRepresentation:bitmap];
 int height=argc>1?685:466;
 auto image=[[NSBitmapImageRep alloc]initWithBitmapDataPlanes:nil pixelsWide:1640 pixelsHigh:height*2
  bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
 [NSGraphicsContext saveGraphicsState];
 auto context=[NSGraphicsContext graphicsContextWithBitmapImageRep:image];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:context.CGContext flipped:YES];
 CGContextTranslateCTM(context.CGContext,0,height*2);CGContextScaleCTM(context.CGContext,2,-2);
 [ink(0xf8f7f2)setFill];NSRectFill(NSMakeRect(0,0,820,height));
 for(int i=0;i<2;i++){
  int x=20+400*i;
  text(i?@"02   NATIVE   /   APPKIT":@"01   APPROVED   /   WEBKIT",NSMakeRect(x,4,380,48),
       12,0x353630,true,NSFontWeightSemibold,NSTextAlignmentLeft,.4);
  [(i?native:ref) drawInRect:NSMakeRect(x,56,380,390) fromRect:NSZeroRect
               operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
 }
 if(argc>1){
  NSDictionary *project=[NSDictionary dictionaryWithContentsOfFile:@(argv[1])];
  require([project[@"tracks"] count]>=2,@"Provide a project with two sample tracks");
  NSArray *tracks=[project[@"tracks"] subarrayWithRange:NSMakeRange(0,2)];
  for(NSDictionary *track in tracks)require([track[@"kind"] isEqual:@"sample"],@"Sample tracks only");
  text(@"03   TIMELINE   /   CONTINUOUS LANES",NSMakeRect(20,452,780,48),12,0x353630,true,NSFontWeightSemibold,NSTextAlignmentLeft,.4);
  timeline(tracks);
 }
 [NSGraphicsContext restoreGraphicsState];
 require([[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
           writeToFile:@"build/controls.png" atomically:YES],@"Write failed");
}}
