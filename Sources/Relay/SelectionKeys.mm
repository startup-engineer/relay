static bool handleSelectionKey(NSEvent *event){
 if(!projectKeysAllowed()||rangePreview||fileOperationPending()||editFocus.kind==EditFocus::Note)return false;
 unsigned flags=event.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagOption|NSEventModifierFlagControl|NSEventModifierFlagShift);
 NSString *key=event.charactersIgnoringModifiers.lowercaseString;
 @try{
  if(flags==NSEventModifierFlagCommand&&[key isEqual:@"a"]){
   if(!event.isARepeat)selectAllClips();
   return true;
  }
  if(flags&~NSEventModifierFlagShift||key.length!=1)return false;
  auto arrow=[key characterAtIndex:0];
  if(arrow<NSUpArrowFunctionKey||arrow>NSRightArrowFunctionKey)return false;
  NSDictionary *head=selectionHead();
  if(!head)return false;
  int row=trackIndex(head);
  int64_t tick=[head[@"tick"] unsignedIntValue];
  int step=arrangementGrid();
  if(arrow==NSLeftArrowFunctionKey)tick-=step;
  if(arrow==NSRightArrowFunctionKey)tick+=step;
  if(arrow==NSUpArrowFunctionKey)--row;
  if(arrow==NSDownArrowFunctionKey)++row;
  row=std::clamp(row,0,int(engine.voices.size())-1);
  tick=std::clamp<int64_t>(tick,0,UINT32_MAX);
  if(!flags&&(selectedClips.count||editTarget().clip)&&(arrow==NSLeftArrowFunctionKey||arrow==NSRightArrowFunctionKey)){
   auto top=clipBounds?[clipBounds[@"startTick"] unsignedIntValue]:[head[@"tick"] unsignedIntValue];
   if(selectedClips.count)for(unsigned i=0;i<engine.voices.size();++i)
    if(selectedLanes[engine.project.tracks[i][@"id"]]){row=i;break;}
   require(arrow==NSRightArrowFunctionKey||top>=unsigned(step),@"Cannot move before the song start");
   tick=int64_t(top)+(arrow==NSLeftArrowFunctionKey?-step:step);
   ArrangementEdit::execute(@"move",nil,pointAt(engine.project.tracks[row][@"id"],tick));
   return true;
  }
  auto point=pointAt(engine.project.tracks[row][@"id"],tick);
  if(flags)extendTo(point);else selectPoint(point);
  TrackStrip *strip=scroll.rows[row];
  [strip scrollRectToVisible:strip.bounds];
  if(tick<ruler.first||tick>=ruler.first+ruler.duration)
   [ruler setViewport:Timeline{std::max(0.,tick-ruler.duration*.5),ruler.duration}];
  return true;
 }@catch(NSException *e){showIssue(e.reason);return true;}
}
