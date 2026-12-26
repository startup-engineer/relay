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

// Only the controls use dB and ±50 pan. The project stores linear amplitude
// and signed pan. Preserve silence at the bottom of the gain fader.
static double faderPosition(bool pan,double value){
 return pan?50*value:value>0?std::max(-60.,20*log10(value)):-60.;
}
static double mixerValue(bool pan,double position){
 return pan?position/50.:position<=-60?0:pow(10.,position/20.);
}
@interface TransportPanel:Canvas
-(void)syncMode;
@end
static TransportPanel *header;
static RelayButton *loopKey;
static RelayKey selectedTransportKey(Transport::Mode mode){
 switch(mode){
  case Transport::Mode::Stopped:return RelayKey::Stop;
  case Transport::Mode::Playing:return RelayKey::Play;
  case Transport::Mode::Paused:return RelayKey::Pause;
 }
}
enum class PlayFrom { Selection, Cursor };
static void requestTransport(RelayKey key,PlayFrom from=PlayFrom::Selection){
 if(isRecording()&&(key==RelayKey::Stop||key==RelayKey::Pause)){
  stopRecordingForTransport(key);
  [header syncMode];
  return;
 }
 switch(key){
  case RelayKey::Play:{
   if(!engine.audio.retry())break;
   auto start=from==PlayFrom::Selection&&!engine.transport.running()?selectionStart():std::nullopt;
   if(!start)engine.transport.play();
   else if(!engine.transport.playFrom(*start))showIssue(@"Position outside seek range");
   break;
  }
  case RelayKey::Pause:engine.transport.pause();break;
  case RelayKey::Stop:engine.transport.stop();break;
  default:return;
 }
 [header syncMode];
}

@implementation TransportPanel
-(void)syncMode{
 auto selected=selectedTransportKey(engine.transport.mode());
 for(NSView *v in self.subviews){
  if(![v isKindOfClass:RelayButton.class])continue;
  RelayButton *key=(RelayButton*)v;
  if(key==loopKey)continue;
  if(key.role==RelayKey::Record||key.role==RelayKey::Overdub)continue; // Recording and playback can both be active.
  if(key.role==RelayKey::Play)key.hidden=selected==RelayKey::Play;
  if(key.role==RelayKey::Pause)key.hidden=selected!=RelayKey::Play;
  BOOL active=key.role==selected;
  if(key.state!=active)key.state=active;
 }
}
-(void)drawRect:(NSRect)dirty{
 [ink(RelayStyle::Surface)setFill];NSRectFill(self.bounds);
 [ink(RelayStyle::Rule)setFill];NSRectFill(NSMakeRect(0,63,NSWidth(self.bounds),1));
 NSRectFill(NSMakeRect(110,22,1,20));
 [ink(RelayStyle::Text)setStroke];
 for(int j=0;j<3;j++){
  auto path=[NSBezierPath bezierPath];path.lineWidth=3.5;
  [path moveToPoint:NSMakePoint(17+j*6,j?41:35)];
  [path lineToPoint:NSMakePoint(27+j*6,j==2?29:23)];[path stroke];
 }
}
@end
@interface TransportClock:Canvas
@property(nonatomic,copy) NSString *position;
@end
@implementation TransportClock
-(void)drawRect:(NSRect)dirty{RelayStyle::counter(self.position,self.bounds);}
@end

static NSString *mixReadout(BOOL pan,double value){
 if(pan)return fabs(value)<.01?@"C":[NSString stringWithFormat:@"%@%.0f",value<0?@"L":@"R",50*fabs(value)];
 return value>0?[NSString stringWithFormat:@"%.1f",20*log10(value)]:@"−∞";
}

@interface SelectorKey:NSPopUpButton
@end
@implementation SelectorKey
-(void)drawRect:(NSRect)dirty{
 NSRect box=NSInsetRect(self.bounds,2,2);
 [ink(RelayStyle::CanvasFill)setFill];NSRectFill(box);
 [ink(RelayStyle::Rule)setFill];NSFrameRect(box);
 NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                       NSForegroundColorAttributeName:ink(RelayStyle::Text)};
 [self.titleOfSelectedItem drawInRect:NSMakeRect(10,round(NSMidY(box))-8,NSWidth(box)-26,16) withAttributes:attrs];
 CGFloat x=NSMaxX(box)-11,y=NSMidY(box);
 auto arrow=[NSBezierPath bezierPath];
 [arrow moveToPoint:NSMakePoint(x-4,y-2)];[arrow lineToPoint:NSMakePoint(x,y+2)];
 [arrow lineToPoint:NSMakePoint(x+4,y-2)];arrow.lineWidth=1.5;
 [ink(RelayStyle::Text)setStroke];[arrow stroke];
}
@end
