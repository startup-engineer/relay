// Drive the same input paths as a mouse click, menu command and physical key.
// Keep the document unchanged for the subsequent presentation fixtures.
static void checkEditKeys(){
 auto before=engine.project.document;
 auto undo=history.undo.count;
 auto reset=[&]{
  while(history.undo.count>undo)[studio undoArrangement:nil];
  assert([engine.project.document isEqual:before]);
 };
 auto key=[](NSString *text,NSEventModifierFlags flags=0,bool repeat=false){
  return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
    timestamp:0 windowNumber:mainWindow.windowNumber context:nil characters:text
    charactersIgnoringModifiers:text isARepeat:repeat keyCode:0];
 };
 auto click=[](NSView *view,CGFloat x,CGFloat y,NSEventModifierFlags flags=0){
  auto p=[view convertPoint:NSMakePoint(x,y) toView:nil];
  auto mouse=[&](NSEventType type){
   return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0
           windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  };
  [view mouseDown:mouse(NSEventTypeLeftMouseDown)];
  [view mouseUp:mouse(NSEventTypeLeftMouseUp)];
 };
 NSMenu *menu=[NSMenu new];addEditItems(menu);
 auto del=[menu itemWithTitle:@"Delete"];
 auto title=[&](NSString *expected){
  assert([studio validateMenuItem:del]&&[del.title isEqual:expected]);
 };
 unsigned selected=engine.selected();
 auto route=engine.project.selected;
 auto duplicate=key(@"d",NSEventModifierFlagCommand);
 auto backspace=key(@"\x7f");
 NSString *track=engine.project.tracks[0][@"id"];
 auto lane=scroll.rows[0].wave;
 [ruler setViewport:Timeline{0,3840}];
 auto audio=@{@"action":@"add",@"track":track,@"id":@"a",@"startFrame":@12000,@"lengthFrames":@24000};
 assert(submitRegionEdit(audio,documentRevision));
 click(lane,NSWidth(lane.bounds)*.20,20);
 title(@"Delete Audio Clip");
 uint64_t first,last;
 assert(focusedClipTicks(first,last)&&first==480&&last==1440);
 auto version=documentRevision;
 click(lane,NSWidth(lane.bounds)*.20,20,NSEventModifierFlagCommand);
 assert(!currentClips().count);
 click(lane,NSWidth(lane.bounds)*.20,20,NSEventModifierFlagCommand);
 assert(selectedClips.count==1);
 click(lane,NSWidth(lane.bounds)*.8,20,NSEventModifierFlagCommand);
 assert([insertion[@"tick"] intValue]==3072);
 click(lane,NSWidth(lane.bounds)*.80,20);
 assert([insertion[@"tick"] intValue]==3120&&[insertion[@"track"] isEqual:track]&&!clipCue.frame());
 auto token=selectionToken;
 [mainWindow sendEvent:key(@"\uf702")];
 assert([insertion[@"tick"] intValue]==2880&&selectionToken!=token);
 [mainWindow sendEvent:key(@"\uf703",NSEventModifierFlagShift)];
 [mainWindow sendEvent:key(@"\uf701",NSEventModifierFlagShift)];
 assert([rangeSelection[@"tracks"] count]==2&&[rangeSelection[@"startTick"] intValue]==2880);
 [mainWindow sendEvent:key(@"a",NSEventModifierFlagCommand)];
 assert(selectedClips.count&&[selectedLanes[track][@"audio"] containsObject:@"a"]);
 auto q=@{@"op":@"selection-set",@"revision":projectRevision(),@"selectionId":selectionToken,
           @"clips":@[clipRef(track,@"audio",@"a")]};
 NSDictionary *result=desktopCommand(q);
 assert([result[@"selection"][@"clips"] isEqual:q[@"clips"]]&&clipCue.frame()==12000);
 assert([desktopCommand(q)[@"code"] isEqual:@"conflict"]&&documentRevision==version&&[engine.project.selected isEqual:route]);
 click(lane,NSWidth(lane.bounds)*.20,20);
 auto previous=history.undo.count;
 [(RelayProjectWindow*)mainWindow copy:nil];
 assert(ArrangementEdit::clipboard.items.size()==1&&history.undo.count==previous);
 selectPoint(pointAt(track,1920));
 [(RelayProjectWindow*)mainWindow paste:nil];
 assert([engine.project.tracks[0][@"regions"] count]==2&&history.undo.count==previous+1);
 [mainWindow sendEvent:key(@"\uf703")];
 assert([engine.project.tracks[0][@"regions"][1][@"startFrame"] intValue]==54000);
 [studio undoArrangement:nil];[studio undoArrangement:nil];
 click(lane,NSWidth(lane.bounds)*.20,20);
 auto audioCue=clipCue.frame();
 [mainWindow sendEvent:key(@"z")];
 assert(ruler.first==480&&ruler.duration==960&&clipCue.frame()==audioCue);
 [mainWindow sendEvent:key(@"x")];
 assert(!ruler.first&&ruler.duration==3840);
 assert([menu performKeyEquivalent:duplicate]);
 auto regions=[]()->NSArray*{return engine.project.tracks[0][@"regions"];};
 assert(regions().count==2&&[regionSelection[@"region"] isEqual:regions()[1][@"id"]]);
 renameTarget(editTarget(),@"  Copy  ",documentRevision);
 assert([regions()[1][@"name"] isEqual:@"Copy"]);
 [mainWindow sendEvent:key(@"\x7f",0,true)];
 assert(regions().count==2);
 [mainWindow sendEvent:backspace];
 assert(regions().count==1&&![studio validateMenuItem:del]&&[route isEqual:engine.project.selected]);
 click(lane,NSWidth(lane.bounds)*.8,20);
 assert(!handleEditKey(backspace));
 reset();
 auto midi=@{@"action":@"add",@"track":route,@"id":@"original",@"startTick":@0};
 editMidi(midi);
 auto parts=[&]()->NSArray*{return engine.project.tracks[selected][@"clip"][@"placements"];};
 lane=scroll.rows[selected].wave;
 click(lane,NSWidth(lane.bounds)*.25,40);
 title(@"Delete MIDI Clip");
 [mainWindow sendEvent:duplicate];
 assert(parts().count==2&&[editTarget().clip[@"id"] isEqual:parts()[1][@"id"]]);
 auto midiCue=clipCue.frame();
 [mainWindow sendEvent:key(@"z")];
 assert(ruler.first==3840&&ruler.duration==3840&&clipCue.frame()==midiCue);
 [mainWindow sendEvent:key(@"x")];
 renameTarget(editTarget(),@"Alternate",documentRevision);
 assert([parts()[1][@"name"] isEqual:@"Alternate"]);
 [mainWindow sendEvent:key(@"\uf728",NSEventModifierFlagFunction)];
 assert(parts().count==1&&!handleEditKey(backspace));
 presentEditor(true);
 click(roll,Roll::x+1,Roll::y+Roll::h*Roll::rows-2);
 assert([parts()[0][@"notes"] count]==1);
 title(@"Delete Note");
 [mainWindow sendEvent:backspace];
 assert(![parts()[0][@"notes"] count]&&parts().count==1&&!handleEditKey(backspace));
 presentEditor(false);reset();
 press(findKey(scroll.rows[selected],RelayKey::Track,selected));
 title(@"Delete Track");
 auto field=[[NSTextView alloc]initWithFrame:NSMakeRect(0,0,80,25)];
 [mainWindow.contentView addSubview:field];
 assert([mainWindow makeFirstResponder:field]);
 assert(!handleEditKey(backspace)&&!handleEditKey(key(@"s"))&&![studio validateMenuItem:del]);
 [mainWindow makeFirstResponder:nil];[field removeFromSuperview];
 auto stale=editTarget();auto revision=documentRevision;
 renameTarget(stale,@"Bass",revision);
 @try{renameTarget(stale,@"Stale",revision);assert(false);}
 @catch(NSException *e){assert([controlError(e)[@"code"] isEqual:@"conflict"]);}
 [mainWindow sendEvent:key(@"0")];[mainWindow sendEvent:key(@"s")];
 auto row=engine.project.tracks[selected];
 assert([row[@"name"] isEqual:@"Bass"]&&[row[@"solo"] boolValue]&&[row[@"mute"] boolValue]);
 [mainWindow sendEvent:key(@"c")];assert(trackArmed(selected));
 [mainWindow sendEvent:key(@"c")];assert(!trackArmed(selected));
 [mainWindow sendEvent:key(@"\uf700",NSEventModifierFlagCommand|NSEventModifierFlagFunction)];
 assert(engine.selected()==selected-1&&[route isEqual:engine.project.selected]);
 [mainWindow sendEvent:key(@"\uf701",NSEventModifierFlagCommand)];
 assert(engine.selected()==selected);
 reset();
 [studio focusRow:0];[studio focusRow:selected];
 assert(!handleEditKey(backspace)&&![studio validateMenuItem:del]);
 [ruler setViewport:Timeline{}];
 dirty=NO;mainWindow.documentEdited=NO;
 puts("PASS: title focus, duplicate, stale rename, Delete clip/note, arm, mute, solo, reorder, text isolation and undo");
}
