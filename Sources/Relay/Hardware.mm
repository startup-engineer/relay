#import "../Controls/RelayControls.h"

static RelayButton *keyFace(NSView *parent,RelayKey role,NSString *name,NSRect face,SEL action,int tag=-1){
 auto b=[[RelayButton alloc]initWithFace:face role:role title:name];
 b.target=NSApp.delegate;b.action=action;b.tag=tag;
 [parent addSubview:b];return b;
}
static RelayButton *cap(NSView *view,NSString *name,NSRect frame,SEL action,int tag=-1){
 return keyFace(view,RelayKey::Action,name,NSInsetRect(frame,2,3),action,tag);
}
static RelayButton *toggleKey(NSView *view,NSString *name,NSRect frame,SEL action){
 auto key=keyFace(view,RelayKey::Toggle,name,NSInsetRect(frame,2,2),action);
 key.target=view;return key;
}

// Only the controls use dB and percent. The project stores linear amplitude
// and signed pan. Preserve silence at the bottom of the gain fader.
static double faderPosition(bool pan,double value){
 return pan?100*value:value>0?std::max(-60.,20*log10(value)):-60.;
}
static double mixerValue(bool pan,double position){
 return pan?position/100.:position<=-60?0:pow(10.,position/20.);
}
@interface TransportPanel:Canvas
-(void)syncMode;
@end
static TransportPanel *header;
static RelayKey selectedTransportKey(Transport::Mode mode){
 switch(mode){
  case Transport::Mode::Stopped:return RelayKey::Stop;
  case Transport::Mode::Playing:return RelayKey::Play;
  case Transport::Mode::Paused:return RelayKey::Pause;
 }
}
static void requestTransport(RelayKey key){
 switch(key){
  case RelayKey::Play:
   if(engine.audio.retry())engine.transport.play();
   break;
  case RelayKey::Pause:engine.transport.pause();break;
  case RelayKey::Stop:engine.transport.stop();break;
  default:return;
 }
 [header syncMode];
}
static void changeTempo(unsigned bpm){
 engine.setBpm(bpm);
 [header syncMode];
}

@implementation TransportPanel
-(void)syncMode{
 auto selected=selectedTransportKey(engine.transport.mode());
 for(NSView *v in self.subviews){
  if(![v isKindOfClass:RelayButton.class])continue;
  RelayButton *key=(RelayButton*)v;
  BOOL active=key.role==selected;
  if(key.state!=active)key.state=active;
 }
}
-(void)drawRect:(NSRect)dirty{
 [[[NSGradient alloc]initWithStartingColor:ink(0xf2f0e9) endingColor:ink(0xdfddd4)]
    drawInRect:self.bounds angle:90];
}
@end
@interface TransportClock:Canvas
@property(nonatomic,copy) NSString *position;
@end
@implementation TransportClock
-(void)drawRect:(NSRect)dirty{RelayStyle::counter(self.position,self.bounds);}
@end

static NSString *mixReadout(BOOL pan,double value){
 if(pan)return fabs(value)<.005?@"C":[NSString stringWithFormat:@"%.0f %@",100*fabs(value),value<0?@"L":@"R"];
 return value>0?[NSString stringWithFormat:@"%.1f",20*log10(value)]:@"−∞";
}

@interface SelectorKey:NSPopUpButton
@end
@implementation SelectorKey
-(void)drawRect:(NSRect)dirty{
 NSRect box=NSInsetRect(self.bounds,2,2);
 [ink(0xf3f2eb)setFill];NSRectFill(box);
 [ink(0x9b9b91)setFill];NSFrameRect(box);
 NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                       NSForegroundColorAttributeName:ink(0x292a26)};
 [self.titleOfSelectedItem drawInRect:NSMakeRect(10,round(NSMidY(box))-8,NSWidth(box)-26,16) withAttributes:attrs];
 CGFloat x=NSMaxX(box)-11,y=NSMidY(box);
 auto arrow=[NSBezierPath bezierPath];
 [arrow moveToPoint:NSMakePoint(x-4,y-2)];[arrow lineToPoint:NSMakePoint(x,y+2)];
 [arrow lineToPoint:NSMakePoint(x+4,y-2)];arrow.lineWidth=1.5;
 [ink(0x363731)setStroke];[arrow stroke];
}
@end
