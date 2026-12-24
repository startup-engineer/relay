// Color changes share the arrangement undo order. They never replace DSP
// objects or publish anything to the render thread.
static void rememberEdit(NSDictionary *entry){
 if(!regionHistory)regionHistory=[NSMutableArray array];
 if(regionHistory.count>=32)[regionHistory removeObjectAtIndex:0];
 [regionHistory addObject:entry];
}
static NSDictionary *colorPalette(){
 NSMutableArray *colors=[NSMutableArray array];
 for(auto &row:TrackColors::palette)for(unsigned value:row)[colors addObject:TrackColors::hex(value)];
 return @{@"columns":@10,@"colors":colors};
}
static void editColors(NSDictionary *q){
 bool undo=[q[@"op"] isEqual:@"colors-undo"];
 checkFields(q,undo?@[]:@[@"edits"]);
 NSMutableDictionary *changes=[NSMutableDictionary dictionary];
 if(undo){
  NSDictionary *patch=regionHistory.lastObject[@"colors"];
  expect(patch!=nil,@"empty_history",@"The latest edit is not a color change");
  [changes addEntriesFromDictionary:patch];
 }else{
  NSArray *edits=q[@"edits"];
  require([edits isKindOfClass:NSArray.class]&&edits.count&&edits.count<=4096,@"Provide 1 to 4096 color edits");
  for(NSDictionary *edit in edits){
   require([edit isKindOfClass:NSDictionary.class],@"Invalid color edit");
   for(NSString *field in edit)
    require([@[@"track",@"region",@"clip",@"color"] containsObject:field],@"Unexpected color field");
   unsigned i=trackIndex(edit);
   id color=edit[@"color"];
   require(color==NSNull.null||TrackColors::valid(color),@"Use #RRGGBB or null");
   require(!edit[@"clip"]||(clipFlag(edit[@"clip"])&&[edit[@"clip"] boolValue]&&!edit[@"region"]),@"Choose a region or clip");
   NSMutableDictionary *patch=changes[edit[@"track"]];
   if(!patch)changes[edit[@"track"]]=patch=[NSMutableDictionary dictionary];
   if(!edit[@"region"]){patch[edit[@"clip"]?@"clipColor":@"color"]=color;continue;}
   NSString *key=textField(edit,@"region");
   NSMutableArray *rows=patch[@"regions"];
   if(!rows)patch[@"regions"]=rows=[engine.project.tracks[i][@"regions"] mutableCopy];
   NSUInteger index=[[rows valueForKey:@"id"] indexOfObject:key];
   expect(rows&&index!=NSNotFound,@"not_found",@"Unknown region");
   NSMutableDictionary *row=[rows[index] mutableCopy];
   if(color==NSNull.null)[row removeObjectForKey:@"color"];else row[@"color"]=color;
   rows[index]=row;
  }
 }
 auto next=[RelayProject read:engine.project.document];
 NSMutableDictionary *inverse=[NSMutableDictionary dictionary];
 for(NSString *key in changes){
  unsigned i=trackIndex(@{@"track":key});
  inverse[key]=[next.tracks[i] dictionaryWithValuesForKeys:[changes[key] allKeys]];
  require([next update:i values:changes[key]],@"Invalid color patch");
 }
 engine.project=next;
 if(undo)[regionHistory removeLastObject];else rememberEdit(@{@"colors":inverse});
 for(unsigned i=0;i<engine.voices.size();i++)if(changes[next.tracks[i][@"id"]]){
  ++engine.voices[i]->laneRevision;
  [scroll.rows[i] syncMix];
  [scroll.rows[i] wave].needsDisplay=YES;
 }
 changed(undo?@"Undid color change":@"Updated colors");
}
