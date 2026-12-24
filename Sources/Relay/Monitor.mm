// Level display consumes interval peaks on the main thread. Inactive channels
// still decay when the engine skips an idle sampler or a silent AU.
@interface Monitor:Canvas {
 float levels[2];
}
@property NSInteger index;
-(void)tick;
@end
@implementation Monitor
-(void)tick {
 if(self.index<0||self.index>=engine.published.load())return;
 auto &mix=engine.voices[self.index]->mix;
 for(int i=0;i<2;i++){
  float next=std::max(mix.meters[i].drain(),levels[i]*.78f);
  if(next<.001f)next=0;
  if(next!=levels[i])self.needsDisplay=YES;
  levels[i]=next;
 }
}
-(void)drawRect:(NSRect)rect{
 float peak=std::max(levels[0],levels[1]);
 for(int ch=0;ch<2;ch++){
  float level=1+std::log10(std::max(.001f,levels[ch]))/3;
  for(int i=0;i<27;i++){
   [ink(i>=level*27?0xbebdb5:levels[ch]>=1?0xb94414:0x33342e)setFill];
   NSRectFill(NSMakeRect(i*5,ch*6+3,4,4));
  }
 }
 NSString *value=peak>0?[NSString stringWithFormat:@"%.1f",20*log10(peak)]:@"−∞";
 [value drawAtPoint:NSMakePoint(141,1) withAttributes:@{
  NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular],
  NSForegroundColorAttributeName:ink(peak>=1?0xb94414:0x454640)}];
}
@end
