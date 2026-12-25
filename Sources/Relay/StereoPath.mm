#include "StreamWaveform.h"
// Immutable after construction. The editor reuses this geometry during gestures.
@interface StereoTrace:NSObject {
 @public
 std::vector<CGRect> columns;
 std::vector<CGPoint> samples;
 CGFloat thickness;
}
-(void)drawWithColor:(NSColor*)color;
@end
@implementation StereoTrace
-(void)drawWithColor:(NSColor*)color{
 auto ctx=NSGraphicsContext.currentContext.CGContext;
 CGContextSaveGState(ctx);
 if(!columns.empty()){
  CGContextSetFillColorWithColor(ctx,color.CGColor);
  // Independent rectangles keep Quartz from sorting thousands of intersecting
  // stroke edges in a single coverage pass on dense or clipped waveforms.
  for(auto rect:columns)CGContextFillRect(ctx,rect);
 }else if(!samples.empty()){
  CGContextSetStrokeColorWithColor(ctx,color.CGColor);
  CGContextSetLineWidth(ctx,thickness);
  CGContextSetLineJoin(ctx,kCGLineJoinBevel);
  size_t stride=samples.size()/2;
  for(size_t c=0;c<2;c++){
   // Bound stroke complexity even for alternating full-scale samples.
   for(size_t i=0;i+1<stride;i+=32){
    CGContextBeginPath(ctx);
    CGContextAddLines(ctx,samples.data()+c*stride+i,std::min(size_t(33),stride-i));
    CGContextStrokePath(ctx);
   }
  }
 }
 CGContextRestoreGState(ctx);
}
@end

static StereoTrace *stereoPath(const SampleData &sample,WaveView view,NSRect box,
                               CGFloat scale,CGFloat gain=1){
 auto trace=[StereoTrace new];
 if(!view.count||size_t(view.start)+view.count>sample.frames()||NSIsEmptyRect(box))return trace;
 unsigned pixels=std::max(1u,unsigned(std::ceil(NSWidth(box)*scale)));
 trace->thickness=std::max(.8,1./scale);
 const double half=NSHeight(box)/4.;
 auto y=[&](unsigned channel,float value){
  return NSMinY(box)+half*(1+2*channel-.97*std::clamp(value*gain,-1.,1.));
 };
 auto stream=sample.streamWave.get();
 auto detail=stream?stream->detail(view,pixels):nullptr;
 if(view.count<=pixels&&(!stream||detail)){
  trace->samples.reserve(2*(view.count+1));
  for(unsigned c=0;c<2;c++){
   for(unsigned i=0;i<=view.count;i++){
    auto frame=view.start+std::min(i,view.count-1);
    float value=detail?detail->peaks[frame-view.start][c].low:sample.pcm[2*frame+c];
    trace->samples.push_back({NSMinX(box)+NSWidth(box)*i/view.count,y(c,value)});
   }
  }
  return trace;
 }
 // While detail loads, spread one envelope column per frame at most.
 pixels=std::min(pixels,view.count);
 trace->columns.reserve(2*pixels);
 auto boundary=[&](size_t j){return view.start+j*view.count/pixels;};
 for(unsigned i=0;i<pixels;i++){
  size_t a=boundary(i),b=boundary(i+1);
  auto values=detail?detail->peaks[i]:stream?stream->query(a,b):sample.waveform.query(sample.pcm,a,b);
  for(unsigned c=0;c<2;c++){
   double top=y(c,values[c].high),bottom=y(c,values[c].low);
   // Meet adjoining columns halfway across a steep transition. Never
   // inspect a sample outside this slice, even at its first or last pixel.
   auto join=[&](size_t frame){
    double mid=(y(c,sample.pcm[2*(frame-1)+c])+y(c,sample.pcm[2*frame+c]))*.5;
    top=std::min(top,mid);bottom=std::max(bottom,mid);
   };
   if(!stream&&i)join(a);
   if(!stream&&i+1<pixels)join(b);
   double x=NSMinX(box)+NSWidth(box)*i/pixels;
   trace->columns.push_back(CGRectMake(x,top-trace->thickness*.5,NSWidth(box)/pixels,
                                       bottom-top+trace->thickness));
  }
 }
 return trace;
}
