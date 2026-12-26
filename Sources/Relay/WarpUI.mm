// Clip-local warp positions. A trimmed region is a window on the rendered
// clip, so trimming the left edge does not move its surviving markers.
namespace WarpUI {
struct Geometry {
 NSArray *markers;
 double offset,length,framesPerTick;
 explicit Geometry(NSDictionary *row):
  markers(row[@"warp"][@"markers"]),offset([row[@"sourceOffsetFrames"] doubleValue]),
  length([row[@"lengthFrames"] doubleValue]),
  framesPerTick([row[@"warp"][@"renderFrames"] doubleValue]/[row[@"warp"][@"ticks"] doubleValue]){}
 double tick(NSUInteger index)const{return [markers[index][@"tick"] doubleValue];}
 double frame(NSUInteger index)const{return tick(index)*framesPerTick-offset;}
 NSUInteger lower(double relativeFrame)const{
  NSUInteger lo=0,hi=markers.count;
  while(lo<hi){
   auto mid=lo+(hi-lo)/2;
   if(frame(mid)<relativeFrame)lo=mid+1;else hi=mid;
  }
  return lo;
 }
 // Index zero and the last marker are fixed endpoints.
 NSUInteger hit(double at,double tolerance)const{
  auto i=lower(at);
  auto visible=[&](NSUInteger n){return n&&n+1<markers.count&&frame(n)>=0&&frame(n)<length;};
  if(i&&visible(i-1)&&(!visible(i)||at-frame(i-1)<frame(i)-at))--i;
  return visible(i)&&fabs(frame(i)-at)<=tolerance?i:0;
 }
 NSArray *toggle(double at,NSUInteger index)const{
  if(index){
   NSMutableArray *next=[markers mutableCopy];[next removeObjectAtIndex:index];return next;
  }
  if(at<0||at>=length)return nil;
  auto i=lower(at);
  if(!i||i>=markers.count)return nil;
  auto target=std::llround((at+offset)/framesPerTick);
  if(target<=tick(i-1)||target>=tick(i)||target*framesPerTick<offset||target*framesPerTick>=offset+length)return nil;
  double a=[markers[i-1][@"sourceFrame"] doubleValue],b=[markers[i][@"sourceFrame"] doubleValue];
  auto source=std::llround(a+(target-tick(i-1))*(b-a)/(tick(i)-tick(i-1)));
  if(source<=a||source>=b)return nil;
  NSMutableArray *next=[markers mutableCopy];
  [next insertObject:@{@"tick":@(target),@"sourceFrame":@(source)} atIndex:i];
  return next;
 }
};

static void submit(NSDictionary *command,uint64_t revision){
 @try{
  checkRevision(revision);
  warpRegion(command,^(NSException *e){if(e)showIssue(e.reason);});
 }@catch(NSException *e){showIssue(e.reason);NSBeep();}
}
static NSDictionary *command(NSString *track,NSDictionary *r,NSDictionary *options){
 NSMutableDictionary *q=[@{@"op":@"region-warp",@"track":track,@"region":r[@"id"]} mutableCopy];
 [q addEntriesFromDictionary:options];
 return q;
}
static void draw(NSDictionary *row,NSRect box,double framesPerPoint,NSUInteger dragging,NSNumber *preview){
 if(!row[@"warp"]||NSWidth(box)<12)return;
 Geometry map(row);
 auto ctx=NSGraphicsContext.currentContext.CGContext;
 CGContextSaveGState(ctx);
 CGContextClipToRect(ctx,box);
 auto visible=CGContextGetClipBoundingBox(ctx);
 if(!CGRectIsEmpty(visible)){
  auto marker=[&](double x,bool moving){
   if(x<NSMinX(box)||x>=NSMaxX(box))return;
   [ink(RelayStyle::Accent) setFill];
   NSRectFill(NSMakeRect(x-.5,NSMinY(box),1,NSHeight(box)));
   double y=NSMaxY(box)-1,w=moving?6:4;
   CGContextMoveToPoint(ctx,x-w,y);
   CGContextAddLineToPoint(ctx,x,y-7);
   CGContextAddLineToPoint(ctx,x+w,y);
   CGContextFillPath(ctx);
  };
  auto first=map.lower((NSMinX(visible)-NSMinX(box)-6)*framesPerPoint);
  for(auto i=std::max<NSUInteger>(first,1);i+1<map.markers.count;++i){
   double x=NSMinX(box)+map.frame(i)/framesPerPoint;
   if(x>NSMaxX(visible)+6)break;
   if(i!=dragging||!preview)marker(x,false);
  }
  if(dragging&&preview)marker(NSMinX(box)+(preview.doubleValue*map.framesPerTick-map.offset)/framesPerPoint,true);
 }
 CGContextRestoreGState(ctx);
}
}

@implementation ClipLane (WarpEditing)
-(void)warpAction:(NSMenuItem*)sender{
 NSDictionary *info=sender.representedObject;
 NSDictionary *command=info[@"command"];
 auto revision=[info[@"revision"] unsignedLongLongValue];
 if(!info[@"prompt"]){WarpUI::submit(command,revision);return;}
 NSAlert *dialog=[NSAlert new];
 bool bars=[info[@"prompt"] isEqual:@"bars"];
 dialog.messageText=bars?@"Fit to Bars":@"Source tempo";
 dialog.informativeText=bars?@"Enter a whole number of bars from 1 to 4,500.":@"Enter the original BPM from 20 to 999. The clip will follow the project tempo.";
 auto field=[[NSTextField alloc]initWithFrame:NSMakeRect(0,0,210,25)];
 field.stringValue=info[@"value"];
 dialog.accessoryView=field;dialog.window.initialFirstResponder=field;
 [dialog addButtonWithTitle:@"Apply"];[dialog addButtonWithTitle:@"Cancel"];
 [dialog beginSheetModalForWindow:mainWindow completionHandler:^(NSModalResponse response){
  if(response!=NSAlertFirstButtonReturn)return;
  NSScanner *scanner=[NSScanner scannerWithString:field.stringValue];
  double value;
  if(![scanner scanDouble:&value]||!scanner.isAtEnd||!std::isfinite(value)||
     (bars?(value<1||value>4500||value!=std::floor(value)):(value<20||value>999))){
   showIssue(dialog.informativeText);return;
  }
  NSMutableDictionary *q=[command mutableCopy];q[info[@"prompt"]]=bars?@(unsigned(value)):@(value);
  WarpUI::submit(q,revision);
 }];
}
-(void)addWarpActions:(NSMenu*)menu track:(NSString*)track row:(NSDictionary*)r frame:(unsigned)frame tolerance:(double)tolerance{
 NSDictionary *warp=r[@"warp"];
 auto item=[&](NSMenu *parent,NSString *title,NSDictionary *options,bool checked=false,NSString *prompt=nil,NSString *value=nil){
  auto action=[parent addItemWithTitle:title action:@selector(warpAction:) keyEquivalent:@""];
  action.target=self;
  NSMutableDictionary *data=[@{@"revision":@(documentRevision),@"command":WarpUI::command(track,r,options)} mutableCopy];
  if(prompt){data[@"prompt"]=prompt;data[@"value"]=value;}
  action.representedObject=data;
  if(checked)action.state=NSControlStateValueOn;
 };
 item(menu,@"Warp",@{@"enabled":@(!warp)},warp!=nil);
 auto submenu=[NSMenu new];
 [menu addItemWithTitle:@"Fit to Bars" action:NULL keyEquivalent:@""].submenu=submenu;
 for(unsigned bars:{1,2,4,8,16,32,64}){
  NSString *title=bars==1?@"1 Bar":[NSString stringWithFormat:@"%u Bars",bars];
  item(submenu,title,@{@"bars":@(bars)},[warp[@"ticks"] unsignedIntValue]==bars*BeatClock::bar);
 }
 item(submenu,@"Custom…",@{},false,@"bars",@"4");
 double hz=[engine.project.arrangement[@"sampleRate"] doubleValue];
 double sourceBPM=warp?[warp[@"ticks"] doubleValue]*60*hz/(BeatClock::ppq*[warp[@"sourceFrames"] doubleValue]):engine.project.bpm;
 item(menu,@"Source BPM…",@{},false,@"bpm",[NSString stringWithFormat:@"%.3f",sourceBPM]);
 auto modes=[NSMenu new];
 [menu addItemWithTitle:@"Warp Mode" action:NULL keyEquivalent:@""].submenu=modes;
 for(NSString *mode in @[@"beats",@"stretch",@"re-pitch"])
  item(modes,mode.capitalizedString,@{@"mode":mode},[warp[@"mode"] isEqual:mode]);
 if(warp){
  WarpUI::Geometry map(r);
  double at=double(frame)-[r[@"startFrame"] doubleValue];
  auto index=map.hit(at,tolerance);
  NSArray *markers=map.toggle(at,index);
  if(markers)item(menu,index?@"Remove Warp Marker":@"Add Warp Marker",@{@"markers":markers});
  [menu addItemWithTitle:@"Drag markers along the bottom edge" action:NULL keyEquivalent:@""];
 }
 [menu addItem:NSMenuItem.separatorItem];
}
@end
