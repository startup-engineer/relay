// View state only. The project owns every point. A preview keeps one tentative
// point and an insertion index until mouse-up, independent of lane length.
static NSMutableDictionary<NSString*,NSDictionary*> *automationChoices;
static NSMenuItem *automationItem(NSMenu *menu,NSString *name,id target,SEL action,id context){
 NSMenuItem *item=[menu addItemWithTitle:name action:action keyEquivalent:@""];
 item.target=target;item.representedObject=context;
 return item;
}

@interface AutomationLane:Canvas{
 NSDictionary *info,*lane,*preview;
 NSString *trackID,*dragRevision;
 NSUInteger index;
 BOOL inserting;
 NSPoint down;
 double dragValue;
}
@property(nonatomic,weak) ClipLane *wave;
-(void)bind:(NSDictionary*)metadata track:(NSDictionary*)track;
-(void)addLaneActions:(NSMenu*)menu;
@end
@implementation AutomationLane
-(void)bind:(NSDictionary*)metadata track:(NSDictionary*)track{
 info=metadata;trackID=track[@"id"];
 lane=Automation::laneFor(track[@"automation"],info[@"target"]);
 preview=nil;dragRevision=nil;self.needsDisplay=YES;
 self.toolTip=@"Click to add · Drag to move · Option for free timing · Shift for fine values · Double-click to delete";
}
-(NSDictionary*)target{return info[@"target"];}
-(NSArray*)points{return lane[@"points"]?:@[];}
-(NSUInteger)count{return self.points.count+(preview&&inserting);}
-(NSDictionary*)point:(NSUInteger)i{
 if(preview&&i==index)return preview;
 return self.points[i-(preview&&inserting&&i>index)];
}
-(NSUInteger)lower:(double)tick{
 NSUInteger lo=0,hi=self.count;
 while(lo<hi){
  auto m=lo+(hi-lo)/2;
  if([[self point:m][@"tick"] doubleValue]<tick)lo=m+1;
  else hi=m;
 }
 return lo;
}
-(double)timeAt:(double)x{return _wave.first+_wave.duration*x/NSWidth(self.bounds);}
-(double)fraction:(double)value{
 double low=[info[@"min"] doubleValue],high=[info[@"max"] doubleValue];
 return high>low?std::clamp((value-low)/(high-low),0.,1.):0.;
}
-(NSPoint)position:(NSDictionary*)p{
 double f=[self fraction:[p[@"value"] doubleValue]];
 return NSMakePoint(([p[@"tick"] doubleValue]-_wave.first)*NSWidth(self.bounds)/_wave.duration,
                    6+(1-f)*(NSHeight(self.bounds)-12));
}
-(NSUInteger)hit:(NSPoint)cursor{
 NSUInteger best=NSNotFound;
 double distance=7;
 for(NSUInteger i=[self lower:[self timeAt:cursor.x-7]];i<self.count;++i){
  auto p=[self position:[self point:i]];
  if(p.x>cursor.x+7)break;
  auto d=hypot(p.x-cursor.x,p.y-cursor.y);
  if(d<distance){distance=d;best=i;}
 }
 return best;
}
-(void)drawRect:(NSRect)dirty{
 if(!info||!_wave)return;
 NSRectClip(self.bounds);
 [[ink(RelayStyle::Surface)colorWithAlphaComponent:.68]setFill];NSRectFillUsingOperation(self.bounds,NSCompositingOperationSourceOver);
 NSColor *color=ink(!lane||[lane[@"enabled"] boolValue]?RelayStyle::Accent:RelayStyle::Secondary);
 [color set];
 auto path=[NSBezierPath bezierPath];path.lineWidth=1.5;
 if(!self.count){
  CGFloat pattern[]={4,3};[path setLineDash:pattern count:2 phase:0];
  double y=[self position:info].y;
  [path moveToPoint:NSMakePoint(0,y)];[path lineToPoint:NSMakePoint(NSWidth(self.bounds),y)];
 }else{
  // Include a point on both sides so crossing ramps retain their true slope.
  NSUInteger first=[self lower:_wave.first],last=[self lower:_wave.first+_wave.duration];
  if(first)--first;
  if(last<self.count)++last;
  auto dots=[NSBezierPath bezierPath];
  BOOL hold=NO;
  CGFloat previousY=0,lastDot=-10;
  for(NSUInteger i=first;i<last;i++){
   NSDictionary *p=[self point:i];
   auto pos=[self position:p];
   if(i==first)[path moveToPoint:NSMakePoint(std::min(0.,pos.x),pos.y)];
   else if(hold)[path lineToPoint:NSMakePoint(pos.x,previousY)];
   [path lineToPoint:pos];
   if(pos.x>=lastDot+4||p==preview){
    [dots appendBezierPathWithOvalInRect:NSMakeRect(pos.x-2.75,pos.y-2.75,5.5,5.5)];
    lastDot=pos.x;
   }
   previousY=pos.y;hold=[p[@"shape"] isEqual:@"hold"];
  }
  if(last==self.count&&path.currentPoint.x<NSWidth(self.bounds))
   [path lineToPoint:NSMakePoint(NSWidth(self.bounds),previousY)];
  [dots fill];
 }
 [path stroke];
 if(preview){
  auto p=[self position:preview];
  NSString *s=[NSString stringWithFormat:@"%u   %.5g",[preview[@"tick"] unsignedIntValue],[preview[@"value"] doubleValue]];
  NSRect box=NSMakeRect(std::clamp(p.x-66.,1.,NSWidth(self.bounds)-133),p.y<30?35:3,132,19);
  Layout::fill(box,RelayStyle::Surface);RelayStyle::text(s,box,11,RelayStyle::Text,true);
 }
}
-(NSDictionary*)command{
 return @{@"op":@"automation-edit",@"track":trackID,@"target":info[@"target"],@"revision":projectRevision()};
}
-(void)submit:(NSDictionary*)base action:(NSDictionary*)action{
 NSMutableDictionary *q=[base mutableCopy];[q addEntriesFromDictionary:action];
 NSDictionary *result=desktopCommand(q);
 if(result[@"error"]){showIssue(result[@"error"]);NSBeep();}
}
-(void)replace:(NSArray*)points command:(NSDictionary*)command{
 [self submit:command action:points.count?@{@"action":@"replace",@"points":points,@"enabled":@YES}:@{@"action":@"delete"}];
}
-(double)clamped:(double)value{
 double low=[info[@"min"] doubleValue],high=[info[@"max"] doubleValue];
 double step=[info[@"step"] doubleValue];
 if(!step&&[info[@"stepped"] boolValue])step=1;
 if(step>0)value=low+step*round((value-low)/step);
 return std::clamp(value,low,high);
}
-(unsigned)tick:(NSEvent*)event at:(double)x{
 double grid=(event.modifierFlags&NSEventModifierFlagOption)?1:BeatClock::ppq/4;
 return unsigned(std::clamp(round([self timeAt:x]/grid)*grid,0.,double(UINT32_MAX)));
}
-(void)mouseDown:(NSEvent*)event{
 if(!info)return;
 cancelMotion(ruler);ruler.following=NO;
 preview=nil;dragRevision=projectRevision();
 down=[self convertPoint:event.locationInWindow fromView:nil];
 index=[self hit:down];inserting=index==NSNotFound;
 if(!inserting&&event.clickCount==2){
  NSMutableArray *points=[self.points mutableCopy];
  [points removeObjectAtIndex:index];
  [self replace:points command:self.command];return;
 }
 if(inserting){
  unsigned tick=[self tick:event at:down.x];
  index=[self lower:tick];
  if(index<self.points.count&&[self.points[index][@"tick"] unsignedIntValue]==tick){
   showIssue(@"Point already on this grid line. Drag it or hold Option for free timing.");return;
  }
  double low=[info[@"min"] doubleValue],high=[info[@"max"] doubleValue];
  double value=high-(high-low)*(down.y-6)/(NSHeight(self.bounds)-12);
  preview=@{@"tick":@(tick),@"value":@([self clamped:value]),@"shape":[info[@"stepped"] boolValue]?@"hold":@"linear"};
 }else preview=self.points[index];
 dragValue=[preview[@"value"] doubleValue];
 self.needsDisplay=YES;
}
-(void)mouseDragged:(NSEvent*)event{
 if(!preview)return;
 NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
 double delta=down.y-p.y;
 if(event.modifierFlags&NSEventModifierFlagShift)delta*=.1;
 double amount=([info[@"max"] doubleValue]-[info[@"min"] doubleValue])*delta/(NSHeight(self.bounds)-12);
 // Keep fractional movement until release so small events can cross a step.
 dragValue=std::clamp(dragValue+amount,[info[@"min"] doubleValue],[info[@"max"] doubleValue]);
 double value=[self clamped:dragValue];
 unsigned tick=fabs(p.x-down.x)<.5?[preview[@"tick"] unsignedIntValue]:[self tick:event at:p.x];
 // Stay between neighbours so the drag cannot replace a hidden point.
 if(index)tick=std::max(tick,[self.points[index-1][@"tick"] unsignedIntValue]+1);
 NSUInteger next=index+!inserting;
 if(next<self.points.count)tick=std::min(tick,[self.points[next][@"tick"] unsignedIntValue]-1);
 preview=@{@"tick":@(tick),@"value":@(value),@"shape":preview[@"shape"]};
 down=p;self.needsDisplay=YES;
}
-(void)mouseUp:(NSEvent*)event{
 if(!preview)return;
 NSDictionary *p=preview;preview=nil;self.needsDisplay=YES;
 if(![projectRevision() isEqual:dragRevision]){showIssue(@"Project changed. Drag again.");return;}
 if(!inserting&&[p isEqual:self.points[index]])return;
 NSMutableArray *points=[self.points mutableCopy];
 if(inserting)[points insertObject:p atIndex:index];else points[index]=p;
 [self replace:points command:self.command];
}
-(void)addLaneActions:(NSMenu*)menu{
 if(!lane)return;
 if(menu.numberOfItems)[menu addItem:NSMenuItem.separatorItem];
 BOOL enabled=[lane[@"enabled"] boolValue];
 automationItem(menu,enabled?@"Disable Automation":@"Re-enable Automation",self,@selector(toggleLane:),
                @{@"base":self.command,@"enabled":@(!enabled)});
 automationItem(menu,@"Delete Automation",self,@selector(deleteLane:),self.command);
}
-(void)toggleLane:(NSMenuItem*)item{
 NSDictionary *q=item.representedObject;
 [self submit:q[@"base"] action:@{@"action":@"enable",@"enabled":q[@"enabled"]}];
}
-(void)deleteLane:(NSMenuItem*)item{[self submit:item.representedObject action:@{@"action":@"delete"}];}
-(NSMenu*)menuForEvent:(NSEvent*)event{
 auto menu=[NSMenu new];
 auto i=[self hit:[self convertPoint:event.locationInWindow fromView:nil]];
 if(i!=NSNotFound){
  NSDictionary *q=@{@"base":self.command,@"index":@(i)};
  automationItem(menu,@"Edit Value…",self,@selector(editValue:),q);
  if(![info[@"stepped"] boolValue]){
   BOOL hold=[self.points[i][@"shape"] isEqual:@"hold"];
   automationItem(menu,hold?@"Linear Ramp":@"Hold Value",self,@selector(changeShape:),q);
  }
  automationItem(menu,@"Delete Point",self,@selector(removePoint:),q);
 }
 [self addLaneActions:menu];
 return menu;
}
-(void)changeShape:(NSMenuItem*)item{[self changePoint:item action:@"shape"];}
-(void)removePoint:(NSMenuItem*)item{[self changePoint:item action:@"delete"];}
-(void)editValue:(NSMenuItem*)item{[self changePoint:item action:@"value"];}
-(NSNumber*)parseValue:(NSString*)text{
 NSScanner *scanner=[NSScanner scannerWithString:text];
 double v;
 if(![scanner scanDouble:&v]||!scanner.isAtEnd||!std::isfinite(v)||v!=[self clamped:v])return nil;
 return @(v);
}
-(void)changePoint:(NSMenuItem*)item action:(NSString*)action{
 NSDictionary *q=item.representedObject;
 if(![self.command isEqual:q[@"base"]]){showIssue(@"Project changed. Choose a point again.");return;}
 NSUInteger i=[q[@"index"] unsignedIntegerValue];
 NSMutableArray *points=[self.points mutableCopy];
 NSMutableDictionary *point=[points[i] mutableCopy];
 if([action isEqual:@"delete"])[points removeObjectAtIndex:i];
 else{
  if([action isEqual:@"shape"])point[@"shape"]=[point[@"shape"] isEqual:@"hold"]?@"linear":@"hold";
  else{
   NSAlert *alert=[NSAlert new];alert.messageText=info[@"name"];
   alert.informativeText=[NSString stringWithFormat:@"Value from %@ to %@",info[@"min"],info[@"max"]];
   auto field=[[NSTextField alloc]initWithFrame:NSMakeRect(0,0,240,26)];
   field.stringValue=[point[@"value"] stringValue];alert.accessoryView=field;alert.window.initialFirstResponder=field;
   [alert addButtonWithTitle:@"Apply"];[alert addButtonWithTitle:@"Cancel"];
   if(alert.runModal!=NSAlertFirstButtonReturn)return;
   NSNumber *value=[self parseValue:field.stringValue];
   if(!value){showIssue(@"Invalid parameter value");return;}
   point[@"value"]=value;
  }
  points[i]=[point copy];
 }
 [self replace:points command:q[@"base"]];
}
@end

static void setAutomationMode(bool active){
 automationMode=active;automationKey.state=active;
 nextSends.hidden=active||returnColumns.count<=2;
 ruler.needsDisplay=YES;
 for(TrackStrip *strip in scroll.rows)[strip syncAutomation];
}
static void refreshAutomation(unsigned index){
 if(automationMode&&index<scroll.rows.count)[scroll.rows[index] syncAutomation];
}
static void chooseAutomation(unsigned index,NSDictionary *target){
 if(!automationChoices)automationChoices=[NSMutableDictionary dictionary];
 automationChoices[engine.project.tracks[index][@"id"]]=target;
 if(!automationMode)setAutomationMode(true);else refreshAutomation(index);
}
static void presentAutomation(NSDictionary *q){
 NSString *mode=textField(q,@"mode");
 require([mode isEqual:@"on"]||[mode isEqual:@"off"],@"Choose on or off");
 if(!q[@"target"]&&!q[@"track"]){setAutomationMode([mode isEqual:@"on"]);return;}
 require([mode isEqual:@"on"]&&Automation::validTarget(q[@"target"]),@"Supply on, track and a valid target");
 unsigned index=uiTrack(textField(q,@"track"));
 expect(automationInfo(index,q[@"target"])!=nil,@"not_found",@"Unavailable automation target");
 chooseAutomation(index,q[@"target"]);
}
@implementation Studio (Automation)
-(void)toggleAutomation:(id)sender{setAutomationMode(!automationMode);}
@end

static NSMenu *revealMenu(TrackStrip *strip,NSDictionary *target){
 auto menu=[NSMenu new];
 automationItem(menu,@"Show Automation",strip,@selector(revealAutomation:),target);
 return menu;
}
@implementation AutomationFader
-(NSMenu*)menuForEvent:(NSEvent*)event{
 NSDictionary *target=self.sendTarget?@{@"kind":@"send",@"return":self.sendTarget}:
    @{@"kind":self.tag%2?@"pan":@"gain"};
 return revealMenu((TrackStrip*)self.superview,target);
}
@end

@implementation TrackStrip (Automation)
-(NSDictionary*)automationTarget{return [_envelope target];}
-(void)moveAutomation{_envelope.needsDisplay=YES;}
-(void)syncAutomation{
 if(!_source||_wave.index>=engine.voices.size())return;
 for(int j=0;j<2;j++)_faders[j].hidden=_sends[j].hidden=automationMode;
 if(!automationMode){
  [_envelope removeFromSuperview];_envelope=nil;
  [_parameter removeFromSuperview];_parameter=nil;
  return;
 }
 auto track=engine.project.tracks[_wave.index];
 if(!_parameter){
  _parameter=keyFace(self,RelayKey::Action,@"",NSMakeRect(8,32,182,21),@selector(chooseParameter:));
  _parameter.target=self;
  _envelope=[[AutomationLane alloc]initWithFrame:_wave.frame];
  _envelope.autoresizingMask=NSViewWidthSizable;
  _envelope.wave=_wave;_envelope.wantsLayer=YES;
  [self addSubview:_envelope];
 }
 NSDictionary *target=automationChoices[track[@"id"]]?:[track[@"automation"] firstObject][@"target"]?:@{@"kind":@"gain"};
 auto info=automationInfo(_wave.index,target);
 if(!info){
  [automationChoices removeObjectForKey:track[@"id"]];
  info=automationInfo(_wave.index,@{@"kind":@"gain"});
 }
 [_envelope bind:info track:track];
 auto lane=Automation::laneFor(track[@"automation"],info[@"target"]);
 NSString *mark=!lane?@"":[lane[@"enabled"] boolValue]?@"●  ":@"○  ";
 _parameter.title=[NSString stringWithFormat:@"%@%@  ▾",mark,info[@"name"]];
 _parameter.accessibilityLabel=[@"Automation · " stringByAppendingString:info[@"name"]];
 _parameter.toolTip=_parameter.accessibilityLabel;
}
-(void)revealAutomation:(NSMenuItem*)item{
 if(_wave.index>=scroll.rows.count||scroll.rows[_wave.index]!=self)return;
 chooseAutomation(_wave.index,item.representedObject);
}
-(NSMenu*)parameterMenu{
 auto track=engine.project.tracks[_wave.index];
 NSDictionary *result=desktopCommand(@{@"op":@"automation-targets",@"track":track[@"id"]});
 if(result[@"error"]){showIssue(result[@"error"]);return nil;}
 auto menu=[NSMenu new];
 // Large AUs may expose thousands of parameters. Index existing lanes once.
 NSMutableDictionary<NSDictionary*,NSDictionary*> *lanes=[NSMutableDictionary dictionary];
 for(NSDictionary *lane in track[@"automation"])lanes[lane[@"target"]]=lane;
 NSMutableDictionary<NSString*,NSMenu*> *groups=[NSMutableDictionary dictionary];
 for(NSDictionary *entry in result[@"targets"]){
  NSDictionary *target=entry[@"target"];
  NSMenu *group=menu;
  NSString *device=target[@"device"];
  BOOL source=[target[@"kind"] isEqual:@"instrument"];
  if(source||device){
   NSString *key=device?:@"source";
   if(!groups[key]){
    NSString *title=@"Instrument";
    if(device){
     NSArray *order=track[@"inserts"];
     NSUInteger i=[[order valueForKey:@"id"] indexOfObject:device];
     if(i>=order.count)continue;
     title=[NSString stringWithFormat:@"%02lu   %@",i+1,order[i][@"name"]];
    }
    groups[key]=[NSMenu new];
    [menu addItemWithTitle:title action:nil keyEquivalent:@""].submenu=groups[key];
   }
   group=groups[key];
  }
  auto item=automationItem(group,entry[@"name"],self,@selector(revealAutomation:),target);
  if(auto lane=lanes[target])item.state=[lane[@"enabled"] boolValue]?NSControlStateValueOn:NSControlStateValueMixed;
 }
 [_envelope addLaneActions:menu];
 return menu;
}
-(void)chooseParameter:(RelayButton*)sender{
 [[self parameterMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(sender.bounds)) inView:sender];
}
@end
