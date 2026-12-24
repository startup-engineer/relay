// Native button tracking, focus and accessibility with a matte keycap.
@interface Keycap:NSButton
@property BOOL lit,transport;
@end
@implementation Keycap
-(void)drawRect:(NSRect)dirtyRect{
 BOOL down=self.highlighted||self.lit;
 NSRect box=NSInsetRect(self.bounds,2,2);
 auto shape=[NSBezierPath bezierPathWithRoundedRect:box xRadius:4 yRadius:4];
 NSColor *top=ink(down?0x464741:0xfaf9f5),*base=ink(down?0x2f302b:0xe5e3db);
 if(self.lit&&[self.title isEqual:@"S"])top=base=ink(0xa64015);
 [[[NSGradient alloc]initWithStartingColor:top endingColor:base]drawInBezierPath:shape angle:90];
 [ink(down?0x30322e:0xaba99f)setStroke];shape.lineWidth=.75;[shape stroke];
 auto color=ink(!self.enabled?0x94948c:down?0xf7f6ee:0x292a26);
 if(self.transport){
  [color setFill];
  CGFloat x=NSMidX(box),y=NSMidY(box);
  if(self.tag==1){
   auto path=[NSBezierPath bezierPath];
   [path moveToPoint:NSMakePoint(x-6,y-8)];[path lineToPoint:NSMakePoint(x+8,y)];
   [path lineToPoint:NSMakePoint(x-6,y+8)];[path closePath];[path fill];
  }else if(self.tag==0){
   for(int offset:{-6,2})NSRectFill(NSMakeRect(x+offset,y-7,4,14));
  }else NSRectFill(NSMakeRect(x-7,y-7,14,14));
 }else{
  NSDictionary *attrs=@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
                         NSForegroundColorAttributeName:color};
  NSSize size=[self.title sizeWithAttributes:attrs];
  [self.title drawAtPoint:NSMakePoint(round(NSMidX(box)-size.width/2),round(NSMidY(box)-size.height/2)) withAttributes:attrs];
 }
}
@end
static Keycap *cap(NSView *v,NSString *name,NSRect frame,SEL action,int tag=-1){
 Keycap *b=[[Keycap alloc]initWithFrame:frame];
 [b setButtonType:NSButtonTypeMomentaryPushIn];
 b.target=NSApp.delegate;b.action=action;b.tag=tag;b.title=name;b.bordered=NO;
 [v addSubview:b];return b;
}
static NSString *mixReadout(BOOL pan,double value){
 if(pan)return fabs(value)<.005?@"C":[NSString stringWithFormat:@"%@ %.0f",value<0?@"L":@"R",100*fabs(value)];
 return value>0?[NSString stringWithFormat:@"%.1f",20*log10(value)]:@"−∞";
}
