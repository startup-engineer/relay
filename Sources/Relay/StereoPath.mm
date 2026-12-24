// Build once per viewport on the UI thread. No PCM access during cursor animation.
static NSBezierPath *stereoPath(const SampleData &sample,WaveView view,NSRect box,
                                CGFloat scale,CGFloat gain=1){
 auto path=[NSBezierPath bezierPath];
 if(!view.count||size_t(view.start)+view.count>sample.pcm.size()/2||NSWidth(box)<=0)return path;
 unsigned pixels=std::max(1u,unsigned(std::ceil(NSWidth(box)*scale)));
 path.lineWidth=std::max(.8,1./scale);
 const double half=NSHeight(box)/4.;
 auto point=[&](unsigned channel,double x,float value){
  return NSMakePoint(NSMinX(box)+NSWidth(box)*x,
   NSMinY(box)+half*(1+2*channel-.97*std::clamp(value*gain,-1.,1.)));
 };
 if(view.count<=pixels){
  for(unsigned c=0;c<2;c++){
   for(unsigned i=0;i<view.count;i++){
    auto p=point(c,double(i)/view.count,sample.pcm[2*(view.start+i)+c]);
    if(i)[path lineToPoint:p];else [path moveToPoint:p];
   }
   [path lineToPoint:point(c,1,sample.pcm[2*(view.start+view.count-1)+c])];
  }
  return path;
 }
 // Connect each column’s extrema using its endpoint slope for continuity.
 NSBezierPath *channels[2]={[NSBezierPath bezierPath],[NSBezierPath bezierPath]};
 for(unsigned i=0;i<pixels;i++){
  auto boundary=[&](size_t j){return view.start+j*view.count/pixels;};
  size_t a=boundary(i),b=boundary(i+1);
  auto values=sample.waveform.query(sample.pcm,a,b);
  for(unsigned c=0;c<2;c++){
   auto r=values[c];
   if(sample.pcm[2*a+c]>sample.pcm[2*(b-1)+c])std::swap(r.low,r.high);
   double x=(i+.5)/pixels;
   auto first=point(c,x,r.low);
   if(i)[channels[c] lineToPoint:first];else [channels[c] moveToPoint:first];
   [channels[c] lineToPoint:point(c,x,r.high)];
  }
 }
 for(auto channel:channels)[path appendBezierPath:channel];
 path.lineJoinStyle=NSLineJoinStyleBevel;
 return path;
}
