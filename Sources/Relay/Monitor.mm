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
 auto fraction=[](float level){return 1+std::log10(std::max(.001f,level))/3;};
 RelayStyle::meter(NSMakeRect(0,3,136,10),fraction(levels[0]),fraction(levels[1]));
 NSString *value=peak>0?[NSString stringWithFormat:@"%.1f",20*log10(peak)]:@"−∞";
 RelayStyle::text(value,NSMakeRect(138,0,46,16),11,peak>=1?0xb94414:0x242521,
                  true,NSFontWeightRegular,NSTextAlignmentRight);
}
@end
