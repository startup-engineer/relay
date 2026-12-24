// Level display consumes interval peaks on the main thread. Inactive channels
// still decay when the engine skips an idle sampler or a silent AU.
@interface Monitor:Canvas {
 float levels[2];
}
@property NSInteger index;
-(void)tick;
-(void)consume:(MeterPeak*)peaks;
@end
@implementation Monitor
-(void)tick {
 if(self.index<0||self.index>=engine.voices.size())return;
 [self consume:engine.voices[self.index]->mix.meters];
}
-(void)consume:(MeterPeak*)peaks{
 for(int i=0;i<2;i++){
  float next=std::max(peaks[i].drain(),levels[i]*.78f);
  if(next<.001f)next=0;
  if(next!=levels[i])self.needsDisplay=YES;
  levels[i]=next;
 }
}
-(void)drawRect:(NSRect)rect{
 auto fraction=[](float level){return 1+std::log10(std::max(.001f,level))/3;};
 RelayStyle::meter(self.bounds,fraction(levels[0]),fraction(levels[1]));
}
@end
