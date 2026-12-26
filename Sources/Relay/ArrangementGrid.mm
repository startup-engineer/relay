// Session UI only. Store the straight division so triplets round-trip exactly.
// The ruler, lanes and all gesture handlers resolve the same ticks at each zoom.
struct ArrangementGrid {
 static constexpr unsigned smallest=BeatClock::bar/128,largest=BeatClock::bar*16;
 unsigned step=BeatClock::ppq/4;
 bool triplet=false,snap=true,adaptive=false;

 static bool validStep(unsigned ticks){
  auto factor=ticks/smallest;
  return ticks>=smallest&&ticks<=largest&&ticks%smallest==0&&!(factor&(factor-1));
 }
 unsigned straight(double span,double width)const{
  if(!adaptive)return step;
  unsigned ticks=smallest;
  while(ticks<largest&&ticks*width<12*span)ticks*=2;
  return ticks;
 }
 unsigned ticks(double span,double width)const{
  auto base=straight(span,width);
  return triplet?base*2/3:base;
 }
};
static ArrangementGrid editGrid;
static unsigned arrangementGrid();
static unsigned snapGrid(NSEventModifierFlags flags){
 return editGrid.snap&&!(flags&NSEventModifierFlagCommand)?arrangementGrid():0;
}

// Draw beneath the transparent tiles. Changing grid settings must never
// invalidate waveform caches or share mutable settings with page workers.
static void drawArrangementGrid(Timeline view,NSRect bounds,CGFloat scale){
 if(NSIsEmptyRect(bounds))return;
 auto size=bounds.size;
 auto context=NSGraphicsContext.currentContext.CGContext;
 auto draw=[&](double step,CGFloat opacity){
  CGContextSetAlpha(context,opacity);
  for(double t=ceil(view.first/step)*step;t<view.first+view.duration;t+=step){
   double x=round(size.width*view.fraction(t)*scale)/scale;
   CGContextFillRect(context,CGRectMake(x,0,1/scale,size.height));
  }
 };
 CGContextSaveGState(context);
 CGContextTranslateCTM(context,bounds.origin.x,bounds.origin.y);
 CGContextSetFillColorWithColor(context,ink(Layout::graphite).CGColor);
 double step=editGrid.ticks(view.duration,size.width);
 // Suppress subdivisions that would merge into a solid block in Fit.
 while(step*size.width<5*view.duration)step*=2;
 draw(step,editGrid.snap?.085:.045);
 draw(view.division(),.12);
 CGContextRestoreGState(context);
}
