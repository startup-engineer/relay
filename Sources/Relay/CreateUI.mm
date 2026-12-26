// A single set of actions for the menu bar, blank space and empty project.
// Recheck at invocation because the project may change while a menu is open.
static bool canCreateTrack(SEL action){
 if(recording||!canStartImport()||engine.voices.size()>=32)return false;
 if(action==@selector(chooseInstrument:)||action==@selector(addInstrument:))return picker.numberOfItems>0;
 return true;
}

static bool isCreateAction(SEL action){
 return action==@selector(insertMidiTrack:)||action==@selector(insertAudioTrack:)||action==@selector(insertReturnTrack:)||
        action==@selector(chooseInstrument:)||action==@selector(addSample:);
}

static NSMenu *createMenu(){
 NSMenu *menu=[[NSMenu alloc]initWithTitle:@"Create"];
 auto add=[&](NSString *title,SEL action,NSString *key=@"",NSEventModifierFlags extra=0){
  auto item=[menu addItemWithTitle:title action:action keyEquivalent:key];
  item.target=studio;
  if(key.length)item.keyEquivalentModifierMask=NSEventModifierFlagCommand|extra;
 };
 add(@"Insert Audio Track",@selector(insertAudioTrack:),@"t");
 add(@"Insert MIDI Track",@selector(insertMidiTrack:),@"t",NSEventModifierFlagShift);
 add(@"Insert Return Track",@selector(insertReturnTrack:),@"t",NSEventModifierFlagOption);
 [menu addItem:NSMenuItem.separatorItem];
 add(@"Add Instrument…",@selector(chooseInstrument:));
 add(@"Add Sample…",@selector(addSample:));
 return menu;
}

@interface ArrangementSurface:Canvas
@end
@implementation ArrangementSurface
-(NSMenu*)menuForEvent:(NSEvent*)event{return createMenu();}
@end

static void showCreateActions(NSView *list){
 label(list,@"Create a track",NSMakeRect(30,19,500,36),24,Layout::graphite);
 CGFloat x=28;
 for(NSMenuItem *item in createMenu().itemArray){
  if(item.isSeparatorItem)continue;
  cap(list,item.title,NSMakeRect(x,66,164,34),item.action);
  x+=166;
 }
}

static void updateDeviceControls(){
 sampleButton.enabled=canCreateTrack(@selector(addSample:));
 instrumentButton.enabled=picker.enabled=canCreateTrack(@selector(addInstrument:));
 if(!engine.voices.size()){
  for(NSView *child in scroll.documentView.subviews)
   if([child isKindOfClass:RelayButton.class]){
    RelayButton *button=(RelayButton*)child;
    button.enabled=canCreateTrack(button.action);
   }
 }
}

@implementation Studio (Creation)
-(void)insertMidiTrack:(id)sender{
 if(canCreateTrack(_cmd))submitRecord(@{@"op":@"midi-add",@"revision":projectRevision()});
}
-(void)insertAudioTrack:(id)sender{
 if(canCreateTrack(_cmd))submitRecord(@{@"op":@"audio-add",@"revision":projectRevision()});
}
-(void)insertReturnTrack:(id)sender{
 if(!canCreateTrack(_cmd))return;
 NSArray *names=[engine.project.tracks valueForKey:@"name"];
 unsigned n=1;
 NSString *name;
 do{name=[NSString stringWithFormat:@"Return %u",n++];}while([names containsObject:name]);
 submitSend(@{@"op":@"return-add",@"revision":projectRevision(),@"name":name});
}
-(void)chooseInstrument:(id)sender{
 if(!canCreateTrack(_cmd))return;
 // Use the asynchronously discovered catalog. Never load the toolbar default
 // merely because someone opened the Create menu.
 NSPopUpButton *choices=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(0,0,260,28) pullsDown:NO];
 [choices addItemsWithTitles:picker.itemTitles];
 [choices selectItemAtIndex:picker.indexOfSelectedItem];
 NSAlert *sheet=[NSAlert new];
 sheet.messageText=@"Add Instrument";
 sheet.accessoryView=choices;
 [sheet addButtonWithTitle:@"Add"];
 [sheet addButtonWithTitle:@"Cancel"];
 auto revision=documentRevision;
 [sheet beginSheetModalForWindow:mainWindow completionHandler:^(NSModalResponse response){
  if(response!=NSAlertFirstButtonReturn)return;
  if(revision!=documentRevision){showIssue(@"Project changed. Choose the instrument again.");return;}
  if(!canCreateTrack(@selector(chooseInstrument:)))return;
  [self importInstrument:choices.titleOfSelectedItem client:nil completion:nil];
 }];
}
@end
