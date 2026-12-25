// Main thread only. Never implicitly retarget an edit when keyboard focus changes.
static NSDictionary *clipState(unsigned i){
 auto &v=*engine.voices[i];
 auto t=engine.project.tracks[i];
 return @{@"track":t[@"id"],@"revision":v.revision,@"clip":t[@"clip"]?:emptyClip(),
          @"triggers":@(v.player.triggers.load()),@"bpm":@(engine.transport.bpm()),
          @"ppq":@(BeatClock::ppq),@"root":@(v.slices.root),@"slices":@(v.sampler?v.slices.count:0),
          @"audioLoop":@(v.playing.load())};
}
static NSDictionary *clipCommand(NSDictionary *q,NSString *client){
 NSString *op=q[@"op"];
 NSInteger i=[[engine.project.tracks valueForKey:@"id"] indexOfObject:q[@"track"]];
 require(i!=NSNotFound,@"Unknown clip track");
 NSDictionary *state=clipState(unsigned(i));
 if([op isEqual:@"clip"])return state;
 require([q[@"revision"] isEqual:state[@"revision"]],@"Clip changed. Read the track again before editing.");
 NSDictionary *value=q[@"clip"];
 if([op isEqual:@"clip-double"]){
  NSDictionary *old=state[@"clip"];
  require(!old[@"placements"],@"Use midi-edit duplicate for arranged clips");
  int bars=[old[@"bars"] intValue];
  NSArray *notes=old[@"notes"];
  require(bars<=8&&notes.count<=Clip::limit/2,@"Doubling would exceed the clip limit");
  NSMutableArray *all=[notes mutableCopy];
  for(NSDictionary *note in notes){
   NSMutableDictionary *copy=[note mutableCopy];
   copy[@"tick"]=@([note[@"tick"] intValue]+bars*BeatClock::bar);
   [all addObject:[copy copy]];
  }
  NSMutableDictionary *d=[old mutableCopy];d[@"bars"]=@(bars*2);d[@"notes"]=[all copy];value=[d copy];
 }
 require([value isKindOfClass:NSDictionary.class],@"Provide a MIDI clip");
 commitMidi(unsigned(i),value,engine.voices[i]->editingClip,{client});
 // A whole replacement may reuse the same placement IDs for unrelated material.
 if([op isEqual:@"clip-set"]&&clipCue.kind==ClipCue::Midi&&[clipCue.track isEqual:q[@"track"]])clipCue={};
 [roll bind];
 return clipState(unsigned(i));
}
