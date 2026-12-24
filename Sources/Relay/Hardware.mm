// Native button tracking, focus and accessibility with a matte keycap.
@interface Keycap:NSButton
@property BOOL lit,transport,toggleKey;
@end
@implementation Keycap
-(void)drawRect:(NSRect)dirtyRect{
 BOOL down=self.highlighted||self.lit||(self.toggleKey&&self.state==NSControlStateValueOn);
 NSRect box=NSInsetRect(self.bounds,2,2);
 auto shape=[NSBezierPath bezierPathWithRoundedRect:box xRadius:1 yRadius:1];
 NSColor *top=ink(down?0x464741:0xf6f5ee),*base=ink(down?0x2f302b:0xeae9e1);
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

static Keycap *toggleKey(NSView *view,NSString *name,NSRect frame,SEL action){
 auto key=cap(view,name,frame,action);
 key.target=view;key.toggleKey=YES;
 [key setButtonType:NSButtonTypeToggle];
 return key;
}

// Keep AppKit's hit testing, keyboard increments and value accessibility.
@interface FaderCell:NSSliderCell
@end
@implementation FaderCell
-(void)drawBarInside:(NSRect)rect flipped:(BOOL)flipped{
 NSRect rail=NSMakeRect(NSMinX(rect),floor(NSMidY(rect))-1,NSWidth(rect),2);
 [ink(0x99998f)setFill];NSRectFill(rail);
 CGFloat value=(self.doubleValue-self.minValue)/(self.maxValue-self.minValue);
 CGFloat origin=self.minValue<0?.5:0;
 [ink(0x464741)setFill];
 NSRectFill(NSMakeRect(NSMinX(rail)+NSWidth(rail)*std::min(origin,value),rail.origin.y,
                       NSWidth(rail)*fabs(value-origin),2));
}
-(void)drawKnob:(NSRect)rect{
 CGFloat x=round(NSMidX(rect)),y=round(NSMidY(rect));
 [ink(0x363731)setFill];NSRectFill(NSMakeRect(x-5,y-8,10,16));
 [ink(0xecebe4)setFill];NSRectFill(NSMakeRect(x-.5,y-6,1,12));
}
@end
@interface Fader:NSSlider
@end
@implementation Fader
+(Class)cellClass{return FaderCell.class;}
@end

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
