// Build rows on demand. The inspector retains stable IDs, never a live
// AudioUnit or an editor window. Device edits use the same path as IPC.
@interface DeviceInspector:Canvas {
 NSString *track;
 NSArray *catalog;
 NSTextField *name,*source;
 RelayButton *add;
 NSScrollView *list;
}
-(void)bind;
-(NSMenu*)deviceMenu;
-(BOOL)catalogReady;
@end
@implementation DeviceInspector
-(instancetype)initWithFrame:(NSRect)frame{
 if(!(self=[super initWithFrame:frame]))return nil;
 self.hidden=YES;
 return self;
}
-(void)prepare{
 using namespace Layout;
 label(self,@"Devices",NSMakeRect(16,17,170,22),14,graphite).font=RelayStyle::plex(14,true);
 name=label(self,@"",NSMakeRect(16,56,174,24),14,graphite);
 name.font=RelayStyle::plex(14,true);
 source=label(self,@"",NSMakeRect(16,82,174,20),12,muted);
 add=cap(self,@"+ Audio Effect",NSMakeRect(14,116,160,33),@selector(choose:));
 add.target=self;add.enabled=NO;
 cap(self,@"Sends…",NSMakeRect(14,154,160,33),@selector(chooseSend:)).target=self;
 label(self,@"Insert order",NSMakeRect(sidebar,17,240,22),13,muted);
 list=[[NSScrollView alloc]initWithFrame:NSMakeRect(sidebar,46,NSWidth(self.bounds)-sidebar-14,editorHeight-58)];
 list.autoresizingMask=NSViewWidthSizable;
 list.drawsBackground=NO;list.hasHorizontalScroller=NO;list.hasVerticalScroller=YES;
 list.scrollerStyle=NSScrollerStyleOverlay;
 list.horizontalScrollElasticity=NSScrollElasticityNone;
 [self addSubview:list];
 // Registry scanning must never delay launch, track changes or playback.
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   NSArray *choices=effectCatalog();
   dispatch_async(dispatch_get_main_queue(),^{
    self->catalog=choices;
    self->add.toolTip=choices.count?@"Add an installed AUv2 effect":@"No AUv2 effects found";
    self->add.enabled=choices.count>0;
   });
  }
 });
}
-(void)drawRect:(NSRect)dirty{
 Layout::fill(self.bounds,RelayStyle::Surface);
 Layout::fill(NSMakeRect(0,0,NSWidth(self.bounds),1),RelayStyle::Rule);
}
-(BOOL)catalogReady{return catalog!=nil;}
-(NSMenu*)deviceMenu{
 NSString *selected=track;
 auto revision=documentRevision;
 NSMenu *menu=[NSMenu new];
 for(NSDictionary *item in catalog){
  NSMenuItem *choice=[menu addItemWithTitle:item[@"name"] action:@selector(addDevice:) keyEquivalent:@""];
  choice.target=self;
  choice.representedObject=@{@"track":selected,@"revision":@(revision),@"component":item};
 }
 return menu;
}
-(void)choose:(NSButton*)sender{
 [self.deviceMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(sender.bounds)) inView:sender];
}
-(void)chooseSend:(NSButton*)sender{
 if(![track isEqual:engine.project.selected])return;
 [sendMenu(track) popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(sender.bounds)) inView:sender];
}
-(void)addDevice:(NSMenuItem*)item{
 NSDictionary *choice=item.representedObject;
 if(![choice[@"track"] isEqual:engine.project.selected]||[choice[@"revision"] unsignedLongLongValue]!=documentRevision){
  showIssue(@"The project changed. Choose an effect again.");return;
 }
 @try{deviceAction(@"add",track,nil,choice[@"component"]);}
 @catch(NSException *e){showIssue(e.reason);}
}
-(void)editDevice:(RelayButton*)sender{
 if(![track isEqual:engine.project.selected]||![sender isDescendantOf:list])return;
 NSArray *devices=engine.project.tracks[engine.selected()][@"inserts"];
 NSString *key=sender.identifier;
 NSUInteger slot=[[devices valueForKey:@"id"] indexOfObject:key];
 if(!devices||slot==NSNotFound)return;
 NSString *action;
 NSDictionary *options=@{};
 switch(sender.tag){
  case -1:case 1:action=@"move";options=@{@"index":@(NSInteger(slot)+sender.tag)};break;
  case 2:action=@"bypass";options=@{@"bypass":@(![devices[slot][@"bypass"] boolValue])};break;
  case 3:action=@"editor";break;
  case 4:action=@"remove";break;
  default:return;
 }
 @try{
  deviceAction(action,track,key,options);
  if([action isEqual:@"move"]){
   NSUInteger index=[options[@"index"] unsignedIntegerValue];
   NSView *line=list.documentView.subviews[index];
   [line scrollRectToVisible:line.bounds];
  }
 }
 @catch(NSException *e){[self bind];showIssue(e.reason);}
}
-(void)bind{
 if(self.hidden||!engine.current())return;
 if(!list)[self prepare];
 auto row=engine.project.tracks[engine.selected()];
 NSArray *devices=row[@"inserts"];
 bool same=[track isEqual:row[@"id"]];
 auto y=same?NSMinY(list.documentVisibleRect):0.;
 if(same&&devices.count>list.documentView.subviews.count)y=CGFLOAT_MAX;
 track=row[@"id"];
 name.stringValue=row[@"name"];
 source.stringValue=[row[@"kind"] isEqual:@"return"]?@"Return":engine.current()->sampler?@"Sampler":engine.current()->midiOnly?@"MIDI · No instrument":row[@"source"];
 constexpr CGFloat height=43;
 CGFloat width=NSWidth(list.bounds);
 auto rows=[[Canvas alloc]initWithFrame:NSMakeRect(0,0,width,std::max(NSHeight(list.bounds),height*devices.count))];
 rows.autoresizingMask=NSViewWidthSizable;
 if(!devices.count)label(rows,@"No audio effects",NSMakeRect(0,12,420,22),13,Layout::muted);
 for(NSUInteger i=0;i<devices.count;i++){
  NSDictionary *device=devices[i];
  auto line=[[Canvas alloc]initWithFrame:NSMakeRect(0,height*i,width,height)];
  line.autoresizingMask=NSViewWidthSizable;
  [rows addSubview:line];
  label(line,[NSString stringWithFormat:@"%02lu",i+1],NSMakeRect(0,12,36,20),12,Layout::muted).font=RelayStyle::plex(12);
  bool bypass=[device[@"bypass"] boolValue];
  auto title=label(line,device[@"name"],NSMakeRect(42,11,width-405,22),13,bypass?Layout::muted:Layout::graphite);
  title.autoresizingMask=NSViewWidthSizable;
  title.font=RelayStyle::plex(13,true);title.toolTip=device[@"name"];
  auto button=[&](NSString *text,int tag,CGFloat x,CGFloat w,NSString *hint){
   auto key=keyFace(line,tag==2?RelayKey::Toggle:RelayKey::Action,text,NSMakeRect(width-x,9,w,25),@selector(editDevice:),tag);
   key.autoresizingMask=NSViewMinXMargin;
   key.target=self;key.identifier=device[@"id"];key.toolTip=hint;
   key.accessibilityLabel=[NSString stringWithFormat:@"%@ · %@",device[@"name"],hint];
   return key;
  };
  button(@"Bypass",2,352,72,@"Bypass effect").state=bypass;
  button(@"Editor",3,272,68,@"Open editor");
  button(@"↑",-1,196,33,@"Move earlier").enabled=i>0;
  button(@"↓",1,158,33,@"Move later").enabled=i+1<devices.count;
  button(@"Remove",4,113,84,@"Remove effect");
 }
 list.documentView=rows;
 [list.contentView scrollToPoint:NSMakePoint(0,std::min(y,NSHeight(rows.bounds)-NSHeight(list.bounds)))];
}
@end

static void refreshDevices(){[(DeviceInspector*)devicePanel bind];}
