static void checkWarp(NSString *dir,NSString *sample){
 auto run=[](NSDictionary *q){finishOperation(beginOperation(q));};
 run(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES});
 success(@{@"op":@"audio-add",@"revision":revision()});
 NSString *track=engine.project.selected;
 run(@{@"op":@"regions-place",@"revision":revision(),@"track":track,@"path":sample,@"startFrame":@0,@"id":@"loop"});
 auto row=[&]()->NSDictionary *{return trackState(track)[@"regions"][0];};
 auto warp=[&](NSDictionary *options){
  NSMutableDictionary *q=[@{@"op":@"region-warp",@"track":track,@"revision":revision(),@"region":@"loop"} mutableCopy];
  [q addEntriesFromDictionary:options];
  return q;
 };
 unsigned hz=lround(rate);
 auto original=row();
 run(warp(@{@"bars":@1}));
 assert([row()[@"lengthFrames"] unsignedIntValue]==hz*2&&[row()[@"warp"][@"mode"] isEqual:@"beats"]);
 assert([engine.project.formatVersion intValue]==8);
 auto before=revision();
 rejected(warp(@{@"markers":@[@{@"sourceFrame":@0,@"tick":@0},@{@"sourceFrame":@(hz),@"tick":@0}]}));
 assert([revision() isEqual:before]);
 auto pending=beginOperation(warp(@{@"bpm":@120}));
 dispatch_async(dispatch_get_main_queue(),^{changed(@"Intervening edit");});
 assert([finishOperation(pending,false)[@"code"] isEqual:@"conflict"]);
 run(warp(@{@"mode":@"stretch",@"markers":@[@{@"sourceFrame":@0,@"tick":@0},
  @{@"sourceFrame":@(hz/2),@"tick":@960},@{@"sourceFrame":@(hz),@"tick":@3840}]}));
 auto fitted=row();
 run(@{@"op":@"tempo",@"bpm":@150});
 assert([row()[@"lengthFrames"] unsignedIntValue]==hz*8/5&&engine.transport.bpm()==150);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([row() isEqual:fitted]&&engine.transport.bpm()==120);
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert(engine.transport.bpm()==150);
 NSString *path=[dir stringByAppendingPathComponent:@"Warp test.relayproject"];
 run(@{@"op":@"project-save-as",@"path":path,@"revision":revision()});
 auto saved=row();
 run(@{@"op":@"project-open",@"path":path,@"revision":revision()});
 assert([row() isEqual:saved]);
 success(@{@"op":@"regions-edit",@"revision":revision(),@"edits":@[
   @{@"action":@"split",@"track":track,@"region":@"loop",@"atFrame":@(hz*2/5)}]});
 assert([resources()[@"live"][@"assets"] unsignedIntValue]==1);
 run(@{@"op":@"tempo",@"bpm":@137});
 NSArray *parts=trackState(track)[@"regions"];
 assert([parts[0][@"lengthFrames"] isEqual:parts[1][@"startFrame"]]);
 assert([parts[1][@"startFrame"] isEqual:parts[1][@"sourceOffsetFrames"]]);
 success(@{@"op":@"project-undo",@"revision":revision()});
 success(@{@"op":@"project-undo",@"revision":revision()});
 run(warp(@{@"enabled":@NO}));
 assert([row() isEqual:original]);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert([row() isEqual:saved]);
 NSString *longFile=[dir stringByAppendingPathComponent:@"Warp stream.wav"];
 writeSilence(longFile,32);
 run(@{@"op":@"regions-place",@"revision":revision(),@"track":track,@"path":longFile,@"startFrame":@(hz*4),@"id":@"long"});
 run(@{@"op":@"region-warp",@"track":track,@"revision":revision(),@"region":@"long",@"bars":@21,@"mode":@"re-pitch"});
 NSDictionary *usage=resources()[@"live"];
 assert([usage[@"temporaryBytes"] unsignedLongLongValue]==uint64_t(hz)*336/10*8);
 assert([usage[@"streamDescriptors"] intValue]==2);
 // A converted sampler starts with a one-second repeat period. Warping
 // it to a longer bar must update that period without changing its keys.
 run(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES});
 run(addSample(sample));
 track=engine.project.selected;
 success(@{@"op":@"regions-edit",@"revision":revision(),@"loopFrames":@(hz),@"edits":@[
  @{@"action":@"add",@"track":track,@"id":@"loop",@"lengthFrames":@(hz),@"startFrame":@0}]});
 run(warp(@{@"bars":@1}));
 assert(engine.current()->regions.spans.back().end==2*hz&&engine.current()->length()==hz);
 run(@{@"op":@"tempo",@"bpm":@80});
 assert(engine.current()->regions.spans.back().end==3*hz);
 success(@{@"op":@"project-undo",@"revision":revision()});
 assert(engine.current()->regions.spans.back().end==2*hz);
 run(warp(@{@"enabled":@NO}));
 assert(engine.current()->regions.spans.back().end==hz);
 success(@{@"op":@"audio-add",@"revision":revision()});
 run(@{@"op":@"regions-place",@"revision":revision(),@"track":engine.project.selected,@"path":sample,@"startFrame":@0});
 run(warp(@{@"bars":@1}));
 assert(!engine.project.arrangement[@"loopFrames"]&&[row()[@"lengthFrames"] unsignedIntValue]==2*hz);
 puts("PASS: warp, conflict, split sharing, tempo follow, undo, redo, reopen and original source recovery");
}
