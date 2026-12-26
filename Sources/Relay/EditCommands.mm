// Edit commands resolve the current target at invocation. A focused clip
// disappearing must never turn a Delete into deletion of the entire track.
static bool projectKeysAllowed(){
 return mainWindow&&(!NSApp.keyWindow||NSApp.keyWindow==mainWindow)&&!NSApp.modalWindow&&
        !mainWindow.attachedSheet&&![mainWindow.firstResponder isKindOfClass:NSText.class];
}

enum class EditCommand {Delete,Duplicate,Rename,Mute,Solo,Arm,Up,Down,Split,NewMidi};
template<class Command> struct Shortcut {
 Command command;
 NSString *title,*key;
 NSEventModifierFlags modifiers;
 void addTo(NSMenu *menu,SEL action)const{
  auto item=[menu addItemWithTitle:title action:action keyEquivalent:key];
  item.tag=NSInteger(command);item.target=studio;item.keyEquivalentModifierMask=modifiers;
 }
};
template<class Command,size_t N>
static std::optional<Command> shortcutFor(NSEvent *event,const Shortcut<Command> (&bindings)[N]){
 if(!projectKeysAllowed())return {};
 auto mask=NSEventModifierFlagCommand|NSEventModifierFlagOption|NSEventModifierFlagControl|NSEventModifierFlagShift;
 auto flags=event.modifierFlags&mask;
 auto value=event.charactersIgnoringModifiers.lowercaseString;
 if([value isEqual:@"\b"]||[value isEqual:@"\uf728"])value=@"\x7f";
 // Keyboard layouts can require Shift to type a plus sign.
 if([value isEqual:@"+"])flags&=~NSEventModifierFlagShift;
 for(auto &binding:bindings)
  if(binding.modifiers==flags&&[value isEqual:binding.key])return binding.command;
 return {};
}
static const Shortcut<EditCommand> editBindings[]={
 {EditCommand::Delete,@"Delete",@"\x7f",0},
 {EditCommand::Duplicate,@"Duplicate",@"d",NSEventModifierFlagCommand},
 {EditCommand::Rename,@"Rename",@"r",NSEventModifierFlagCommand},
 {EditCommand::Mute,@"Mute Track",@"0",0},
 {EditCommand::Solo,@"Solo Track",@"s",0},
 {EditCommand::Arm,@"Arm Track",@"c",0},
 {EditCommand::Up,@"Move Track Up",@"\uf700",NSEventModifierFlagCommand},
 {EditCommand::Down,@"Move Track Down",@"\uf701",NSEventModifierFlagCommand},
 {EditCommand::Split,@"Split",@"e",NSEventModifierFlagCommand},
 {EditCommand::NewMidi,@"Insert MIDI Clip",@"m",NSEventModifierFlagCommand|NSEventModifierFlagShift}
};
static void addEditItems(NSMenu *menu){
 for(auto &binding:editBindings){
  if(binding.command==EditCommand::Mute)[menu addItem:NSMenuItem.separatorItem];
  binding.addTo(menu,@selector(performEdit:));
 }
 [menu addItem:NSMenuItem.separatorItem];
}

struct EditTarget {
 EditFocus::Kind kind=EditFocus::None;
 unsigned index=0;
 NSDictionary *row=nil,*clip=nil;
 NSString *label()const{
  switch(kind){
   case EditFocus::Title:return @"Track";
   case EditFocus::Midi:return @"MIDI Clip";
   case EditFocus::Audio:return @"Audio Clip";
   case EditFocus::Note:return @"Note";
   default:return nil;
  }
 }
 bool accepts(EditCommand command)const{
  if(rangePreview||fileOperationPending()||!projectKeysAllowed())return false;
  if(command==EditCommand::Split||command==EditCommand::NewMidi)return !isRecording()&&(insertion||rangeSelection);
  if((command==EditCommand::Delete||command==EditCommand::Duplicate)&&(rangeSelection||selectedClips.count))return !isRecording();
  if(kind==EditFocus::None)return false;
  if(command==EditCommand::Delete)return kind!=EditFocus::Title||!recording;
  if(kind==EditFocus::Note)return false;
  if(command==EditCommand::Rename)return true;
  if(kind!=EditFocus::Title)return command==EditCommand::Duplicate;
  switch(command){
   case EditCommand::Up:return index>0&&!recording;
   case EditCommand::Down:return index+1<engine.voices.size()&&!recording;
   case EditCommand::Arm:return !recording&&!engine.voices[index]->isReturn;
   case EditCommand::Mute:case EditCommand::Solo:return true;
   default:return false;
  }
 }
};
static EditTarget editTarget(){
 if(editFocus.kind==EditFocus::None||rangeSelection)return {};
 for(unsigned i=0;i<engine.voices.size();i++){
  auto &voice=*engine.voices[i];
  if(voice.port.id!=editFocus.port)continue;
  auto row=engine.project.tracks[i];
  bool audio=editFocus.kind==EditFocus::Audio;
  if(!audio&&engine.selected()!=i)return {};
  if(editFocus.kind==EditFocus::Title)return {EditFocus::Title,i,row};
  if(editFocus.kind==EditFocus::Note)
   return [roll hasEditableNote]?EditTarget{EditFocus::Note,i,row}:EditTarget{};
  if(audio){
   if(![regionSelection[@"track"] isEqual:row[@"id"]]||![regionSelection[@"region"] isEqual:editFocus.clip])return {};
  }else if(![voice.editingClip isEqual:editFocus.clip])return {};
  for(NSDictionary *clip in (audio?row[@"regions"]:midiLaneForTrack(row)[@"placements"]))
   if([clip[@"id"] isEqual:editFocus.clip])return {editFocus.kind,i,row,clip};
  break;
 }
 return {};
}
static bool focusedClipTicks(uint64_t &first,uint64_t &last){
 auto t=editTarget();
 if(!t.clip)return false;
 if(t.kind==EditFocus::Midi){
  first=[t.clip[@"startTick"] unsignedLongLongValue];last=first+midiDurationTicks(t.clip);
 }else{
  BeatClock clock{[engine.project.arrangement[@"sampleRate"] doubleValue],double(engine.project.bpm)};
  uint64_t frame=[t.clip[@"startFrame"] unsignedLongLongValue];
  first=uint64_t(clock.tick(frame));last=clock.lower(frame+[t.clip[@"lengthFrames"] unsignedLongLongValue]);
 }
 return last>first;
}
static bool validateEditItem(NSMenuItem *item){
 auto command=EditCommand(item.tag);
 auto t=editTarget();
 NSString *name=editBindings[item.tag].title;
 bool enabled=t.accepts(command);
 if(enabled){
  if((command==EditCommand::Delete||command==EditCommand::Duplicate)&&(rangeSelection||selectedClips.count))
   name=[name stringByAppendingString:rangeSelection?@" Range":@" Clips"];
  else if(command<=EditCommand::Rename)name=[name stringByAppendingFormat:@" %@",t.label()];
  else if(command==EditCommand::Mute&&[t.row[@"mute"] boolValue])name=@"Unmute Track";
  else if(command==EditCommand::Solo&&[t.row[@"solo"] boolValue])name=@"Unsolo Track";
  else if(command==EditCommand::Arm&&trackArmed(t.index))name=@"Disarm Track";
 }
 if(![item.title isEqual:name])item.title=name;
 return enabled;
}
static void renameTarget(EditTarget t,NSString *name,uint64_t revision){
 checkRevision(revision);
 auto active=editTarget();
 require(!fileOperationPending()&&active.kind==t.kind&&active.index==t.index&&
         (!t.clip||[active.clip[@"id"] isEqual:t.clip[@"id"]]),@"Selection changed. Rename again.");
 name=[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
 require(name.length,@"Enter a name");
 NSString *key=t.row[@"id"];
 if(t.kind==EditFocus::Title)renameTrack(t.index,name,{});
 else if(t.kind==EditFocus::Audio)
  submitRegionEdit(@{@"action":@"rename",@"track":key,@"region":t.clip[@"id"],@"name":name},revision);
 else editMidi(@{@"track":key,@"id":t.clip[@"id"],@"action":@"update",@"name":name});
}
static void promptRename(EditTarget t){
 auto revision=documentRevision;
 NSAlert *dialog=[NSAlert new];
 dialog.messageText=[@"Rename " stringByAppendingString:t.label()];
 auto field=[[NSTextField alloc]initWithFrame:NSMakeRect(0,0,280,25)];
 field.stringValue=t.clip[@"name"]?:t.row[@"name"];
 dialog.accessoryView=field;dialog.window.initialFirstResponder=field;
 [dialog addButtonWithTitle:@"Rename"];[dialog addButtonWithTitle:@"Cancel"];
 [dialog beginSheetModalForWindow:mainWindow completionHandler:^(NSModalResponse response){
  if(response!=NSAlertFirstButtonReturn)return;
  @try{renameTarget(t,field.stringValue,revision);}
  @catch(NSException *e){showIssue(e.reason);NSBeep();}
 }];
}
static bool performEditCommand(EditCommand command){
 auto t=editTarget();
 if(!t.accepts(command))return false;
 @try{
  if(command==EditCommand::Rename){promptRename(t);return true;}
  if(command==EditCommand::Split||command==EditCommand::NewMidi){
   ArrangementEdit::execute(command==EditCommand::Split?@"split":@"new-midi");return true;
  }
  if(rangeSelection||selectedClips.count){
   ArrangementEdit::execute(command==EditCommand::Delete?@"delete":@"duplicate");return true;
  }
  auto i=t.index;
  NSString *key=t.row[@"id"];
  bool copy=command==EditCommand::Duplicate;
  if(t.kind==EditFocus::Note)[roll remove:nil];
  else if(t.kind==EditFocus::Audio){
   auto edit=copy?duplicateRegion(t.clip,t.row):@{@"track":key,@"region":t.clip[@"id"],@"action":@"delete"};
   require(edit,@"No room for another audio clip");
   submitRegionEdit(edit,documentRevision);
  }else if(t.kind==EditFocus::Midi){
   NSMutableDictionary *edit=copy?[duplicateMidi(t.clip,midiLaneForTrack(t.row)[@"placements"]) mutableCopy]:
                  [@{@"action":@"delete",@"id":t.clip[@"id"]} mutableCopy];
   edit[@"track"]=key;
   submitMidiEdit(edit,documentRevision);
  }else if(command==EditCommand::Delete)[studio removeTrack:nil];
  else if(command==EditCommand::Arm)armTrack(@{@"track":key,@"armed":@(!trackArmed(i))});
  else if(command==EditCommand::Up||command==EditCommand::Down)
   editTrack(@{@"op":@"track-move",@"index":@(command==EditCommand::Up?i-1:i+1)},i);
  else{
   NSString *field=command==EditCommand::Solo?@"solo":@"mute";
   editTrack(@{@"op":@"track-mix",field:@(![t.row[field] boolValue])},i);
  }
  if(command==EditCommand::Delete&&t.kind!=EditFocus::Title)editFocus={};
 }@catch(NSException *e){showIssue(e.reason);NSBeep();}
 return true;
}
static bool handleEditKey(NSEvent *event){
 auto command=shortcutFor(event,editBindings);
 return command&&(event.isARepeat||performEditCommand(*command));
}
