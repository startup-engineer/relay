// Cache waveform geometry once per binding. Drawing only changes the played region.
static NSBezierPath *waveformPath(const Track &track,NSRect area,size_t columns,CGFloat gap){
 NSBezierPath *path=[NSBezierPath bezierPath];
 const auto &sample=track.sample;
 CGFloat step=area.size.width/columns;
 for(size_t i=0;i<columns;++i){
  size_t start=i*track.length()/columns;
  auto ranges=sample.waveform.query(sample.pcm,start,std::max(start+1,(i+1)*track.length()/columns));
  float peak=0;
  for(auto r:ranges)peak=std::max({peak,-r.low,r.high});
  CGFloat height=std::clamp(peak*area.size.height,1.,area.size.height);
  [path appendBezierPathWithRect:NSMakeRect(NSMinX(area)+i*step,NSMidY(area)-height/2,step-gap,height)];
 }
 return path;
}

@interface Monitor:Canvas {
 int pixels;
 BOOL clipping;
}
@property NSInteger index;
@property(nonatomic,strong) NSBezierPath *waveform;
-(void)tick;
@end

@implementation Monitor
-(void)tick {
 if(self.index<0||self.index>=engine.published.load())return;
 const auto &v=*engine.voices[self.index];
 float peak=v.mix.peak.load();
 double fraction=_waveform?double(v.position.load())/v.sample.pcm.size():std::min(1.f,peak);
 int next=int(self.bounds.size.width*fraction);
 BOOL hot=!_waveform&&peak>=1;
 if(next==pixels&&hot==clipping)return;
 pixels=next;clipping=hot;self.needsDisplay=YES;
}
-(void)drawRect:(NSRect)rect{
 [ink(0x111419)setFill];NSRectFill(self.bounds);
 NSRect played=NSMakeRect(0,0,pixels,self.bounds.size.height);
 if(!_waveform){
  [ink(clipping?0xfa8268:mint)setFill];NSRectFill(played);
  return;
 }
 [ink(0x8898b9)setFill];[_waveform fill];
 [NSGraphicsContext saveGraphicsState];
 NSRectClip(played);
 [ink(mint)setFill];[_waveform fill];
 [NSGraphicsContext restoreGraphicsState];
 [ink(white)setFill];NSRectFill(NSMakeRect(pixels,0,1,self.bounds.size.height));
}
@end
