static void checkNavigationKeys(){
 auto key=[](NSString *s,NSEventModifierFlags modifiers=0,bool repeat=false){
  return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:modifiers
    timestamp:0 windowNumber:mainWindow.windowNumber context:nil characters:s
    charactersIgnoringModifiers:s isARepeat:repeat keyCode:0];
 };
 auto menu=[NSMenu new];addNavigationItems(menu);
 auto zoom=[menu itemWithTitle:@"Zoom to Selection"],restore=[menu itemWithTitle:@"Restore Previous Zoom"];
 auto follow=[menu itemWithTitle:@"Follow Playback"];
 assert(![studio validateMenuItem:zoom]&&![studio validateMenuItem:restore]);
 assert(!handleNavigationKey(key(@"z",NSEventModifierFlagCommand)));
 assert(!handleNavigationKey(key(@"w",NSEventModifierFlagCommand)));
 auto version=documentRevision;
 auto count=history.undo.count;
 engine.transport.play();
 engine.transport.advance(512);
 auto frame=engine.transport.position();
 [ruler setViewport:Timeline{1280,7680}];
 [mainWindow sendEvent:key(@"+",NSEventModifierFlagShift)];
 assert(ruler.first==3200&&ruler.duration==3840);
 [mainWindow sendEvent:key(@"-")];
 assert(ruler.first==1280&&ruler.duration==7680);
 rangeGesture(@[engine.project.selected],3840,5760,0);
 auto selection=rangeSelection;
 assert([studio validateMenuItem:zoom]&&[menu performKeyEquivalent:key(@"z")]);
 assert(ruler.first==3840&&ruler.duration==1920);
 [mainWindow sendEvent:key(@"z")]; // Never overwrite the prior view on a redundant zoom.
 assert([studio validateMenuItem:restore]);
 [mainWindow sendEvent:key(@"x")];
 assert(ruler.first==1280&&ruler.duration==7680&&!previousZoom);
 assert(rangeSelection==selection);
 clearRange();
 rangeGesture(@[engine.project.selected],1,2,0);
 [mainWindow sendEvent:key(@"z")];
 assert(ruler.first==0&&ruler.duration==BeatClock::ppq);
 clearRange();
 [mainWindow sendEvent:key(@"x")];
 [mainWindow sendEvent:key(@"w")];
 assert(!ruler.first&&ruler.duration==arrangementLength());
 auto mods=NSEventModifierFlagOption|NSEventModifierFlagShift;
 assert(follow.keyEquivalentModifierMask==mods);
 [mainWindow sendEvent:key(@"F",mods)];
 assert(ruler.following&&[studio validateMenuItem:follow]&&follow.state);
 [mainWindow sendEvent:key(@"F",mods,true)];
 assert(ruler.following);
 assert([NSApp sendAction:follow.action to:studio from:follow]&&!ruler.following);
 auto field=[[NSTextView alloc]initWithFrame:NSMakeRect(0,0,100,25)];
 [mainWindow.contentView addSubview:field];assert([mainWindow makeFirstResponder:field]);
 assert(!handleNavigationKey(key(@"+"))&&![studio validateMenuItem:follow]);
 [mainWindow makeFirstResponder:nil];[field removeFromSuperview];
 assert(documentRevision==version&&history.undo.count==count&&engine.transport.running()&&engine.transport.position()==frame);
 engine.transport.stop();engine.transport.advance(512);
 [ruler setViewport:Timeline{}];
 puts("PASS: zoom steps, fit, zoom selection, restore, follow, text focus and playback isolation");
}
