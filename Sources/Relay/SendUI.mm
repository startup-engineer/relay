// A menu can stay open during an external edit. Keep the opening revision
// and stable IDs, and use the same conflict checks as a remote command.
static void submitSend(NSDictionary *command){
 NSDictionary *result=desktopCommand(command);
 if(result[@"error"]){showIssue(result[@"error"]);NSBeep();}
}
@implementation TrackStrip (SendEditing)
-(void)adjustSend:(RelayFader*)slider{
 unsigned i=self.wave.index;
 if(i>=scroll.rows.count||scroll.rows[i]!=self)return;
 @try{
  editSend(@{@"track":engine.project.tracks[i][@"id"],@"target":slider.sendTarget,
             @"gain":@(slider.doubleValue/100.)},{nil,nil,false,slider.editGesture});
 }@catch(NSException *error){
  [self syncSends];showIssue(error.reason);
 }
}
@end
@implementation Studio (SendEditing)
-(void)applySendItem:(NSMenuItem*)item{submitSend(item.representedObject);}
-(void)promptSendItem:(NSMenuItem*)item{
 NSMutableDictionary *command=[item.representedObject mutableCopy];
 BOOL create=[command[@"op"] isEqual:@"return-add"];
 NSAlert *alert=[NSAlert new];
 alert.messageText=create?@"New Return Track":@"Send Level";
 alert.informativeText=create?@"Name the return track.":@"Enter a percentage from 0 to 100. Zero turns off the send.";
 auto field=[[NSTextField alloc]initWithFrame:NSMakeRect(0,0,240,26)];
 field.stringValue=create?@"Return":@([command[@"gain"] doubleValue]*100).stringValue;
 alert.accessoryView=field;alert.window.initialFirstResponder=field;
 [alert addButtonWithTitle:create?@"Create":@"Apply"];[alert addButtonWithTitle:@"Cancel"];
 if(alert.runModal!=NSAlertFirstButtonReturn)return;
 if(create)command[@"name"]=field.stringValue;
 else{
  NSScanner *scanner=[NSScanner scannerWithString:field.stringValue];
  double level;
  if(![scanner scanDouble:&level]||!scanner.isAtEnd||!trackNumberIn(@(level),0,100)){
   showIssue(@"Enter a percentage from 0 to 100");NSBeep();return;
  }
  command[@"gain"]=@(level/100.);
 }
 submitSend(command);
}
@end

static NSMenu *sendMenu(NSString *key){
 NSUInteger i=[[engine.project.tracks valueForKey:@"id"] indexOfObject:key];
 if(i==NSNotFound)return nil;
 NSDictionary *source=engine.project.tracks[i];
 auto revision=projectRevision();
 NSMenu *sends=[NSMenu new];
 auto action=[](NSMenu *menu,NSString *title,NSDictionary *command,SEL selector){
  auto item=[menu addItemWithTitle:title action:selector keyEquivalent:@""];
  item.target=studio;item.representedObject=command;
  return item;
 };
 unsigned index=0;
 for(NSDictionary *row in engine.project.tracks){
  ++index;
  NSString *target=row[@"id"];
  if(![row[@"kind"] isEqual:@"return"]||[target isEqual:source[@"id"]])continue;
  double gain=[source[@"sends"][target] doubleValue];
  NSString *level=gain?[NSString stringWithFormat:@"%.5g%%",gain*100]:@"Off";
  NSString *title=[NSString stringWithFormat:@"%02u   %@   ·   %@",index,row[@"name"],level];
  NSMenu *levels=[NSMenu new];
  [sends addItemWithTitle:title action:NULL keyEquivalent:@""].submenu=levels;
  auto edit=[&](NSNumber *value){
   return @{@"op":@"send-set",@"revision":revision,@"track":source[@"id"],@"target":target,@"gain":value};
  };
  for(NSNumber *amount in @[@0,@0.125,@0.25,@0.5,@0.75,@1]){
   NSString *name=amount.doubleValue?[NSString stringWithFormat:@"%g%%",amount.doubleValue*100]:@"Off";
   auto item=action(levels,name,edit(amount),@selector(applySendItem:));
   if(amount.doubleValue==gain)item.state=NSControlStateValueOn;
  }
  action(levels,@"Custom…",edit(@(gain)),@selector(promptSendItem:));
 }
 if(sends.numberOfItems)[sends addItem:NSMenuItem.separatorItem];
 action(sends,@"New Return Track…",@{@"op":@"return-add",@"revision":revision},@selector(promptSendItem:));
 return sends;
}
static NSMenu *trackMenu(NSString *key){
 auto menu=colorMenu(key,nil,false);
 [menu addItem:NSMenuItem.separatorItem];
 [menu addItemWithTitle:@"Sends" action:NULL keyEquivalent:@""].submenu=sendMenu(key);
 return menu;
}
