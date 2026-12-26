// The menu bar, blank area and empty project all route to the same actions.
static void checkCreationMenus(){
 assert(!scroll.rows.count&&!engine.voices.size());
 history.reset();
 auto menu=createMenu();
 auto rightClick=[](){
  NSPoint blank=[scroll.documentView convertPoint:NSMakePoint(30,150) toView:nil];
  return [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:blank modifierFlags:0 timestamp:0
          windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
 };
 auto context=[scroll.documentView menuForEvent:rightClick()];
 assert(context&&context.numberOfItems==menu.numberOfItems);
 SEL audio=@selector(insertAudioTrack:),send=@selector(insertReturnTrack:);
 auto insert=[menu itemWithTitle:@"Insert Audio Track"];
 auto midi=[menu itemWithTitle:@"Insert MIDI Track"];
 assert(midi.action==@selector(insertMidiTrack:)&&[midi.keyEquivalent isEqual:@"t"]);
 assert(midi.keyEquivalentModifierMask==(NSEventModifierFlagCommand|NSEventModifierFlagShift));
 auto bus=[menu itemWithTitle:@"Insert Return Track"];
 assert(insert.action==audio&&[insert.keyEquivalent isEqual:@"t"]);
 assert(insert.keyEquivalentModifierMask==NSEventModifierFlagCommand);
 assert(bus.action==send&&[bus.keyEquivalent isEqual:@"t"]);
 assert(bus.keyEquivalentModifierMask==(NSEventModifierFlagCommand|NSEventModifierFlagOption));
 assert([menu itemWithTitle:@"Add Sample…"].action==@selector(addSample:));
 auto instrument=[menu itemWithTitle:@"Add Instrument…"];
 assert(instrument.action==@selector(chooseInstrument:));
 RelayButton *audioButton=nil;
 for(NSMenuItem *item in menu.itemArray){
  if(item.isSeparatorItem)continue;
  assert([studio respondsToSelector:item.action]&&item.target==studio);
  assert([context itemWithTitle:item.title].action==item.action);
  RelayButton *choice=nil;
  for(NSView *child in scroll.documentView.subviews)
   if([child isKindOfClass:RelayButton.class]&&[(RelayButton*)child action]==item.action)choice=(RelayButton*)child;
  assert(choice&&choice.target==studio&&[choice.title isEqual:item.title]);
  if(item.action==audio)audioButton=choice;
 }
 assert(!picker.numberOfItems&&![studio validateMenuItem:instrument]);
 [picker addItemWithTitle:@"Offline fixture"];updateDeviceControls();
 assert([studio validateMenuItem:instrument]&&instrumentButton.enabled);
 recording=std::make_unique<Recording>();
 syncRecordingUI();
 for(NSMenuItem *item in menu.itemArray)
  if(!item.isSeparatorItem)assert(![studio validateMenuItem:item]);
 assert(!audioButton.enabled&&!sampleButton.enabled&&!instrumentButton.enabled);
 [studio insertReturnTrack:nil];[studio insertAudioTrack:nil];[studio addInstrument:nil];[studio addSample:nil];
 NSDictionary *rejected=desktopCommand(@{@"op":@"return-add",@"revision":projectRevision(),@"name":@"Busy"});
 assert([rejected[@"code"] isEqual:@"busy"]);
 assert(!engine.voices.size()&&!loadingSamples&&!fileChooser);
 recording.reset();
 [picker removeAllItems];
 syncRecordingUI();
 assert(audioButton.enabled&&sampleButton.enabled&&!instrumentButton.enabled);
 assert([NSApp sendAction:midi.action to:midi.target from:midi]);
 assert(engine.current()->midiOnly&&!roll.hidden&&editorSwitch.enabled);
 [studio undoArrangement:nil];
 assert(!engine.voices.size());
 for(NSView *view in scroll.documentView.subviews)
  if([view isKindOfClass:RelayButton.class]&&[(RelayButton*)view action]==audio)audioButton=(RelayButton*)view;
 press(audioButton);
 assert(engine.voices.size()==1&&engine.voices[0]->audioLane&&history.undo.count==1);
 auto blank=[scroll.documentView menuForEvent:rightClick()];
 auto addBus=[blank itemWithTitle:bus.title];
 assert([NSApp sendAction:addBus.action to:addBus.target from:addBus]);
 assert(engine.voices.size()==2&&engine.voices[1]->isReturn&&history.undo.count==2);
 [studio undoArrangement:nil];
 assert(engine.voices.size()==1&&engine.voices[0]->audioLane);
 [studio undoArrangement:nil];
 assert(!engine.voices.size()&&!history.undo.count);
 history.reset();
 puts("PASS: Create menu, blank space and empty-state commands, recording guards, discovery and undo");
}
