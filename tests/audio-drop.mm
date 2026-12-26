// Exercise AppKit's destination methods without involving Finder or the user pasteboard.
@interface FileDragFixture : NSObject
@property NSPoint draggingLocation;
@property(copy) NSArray *pasteboardItems;
@end
@implementation FileDragFixture
-(NSDragOperation)draggingSourceOperationMask{return NSDragOperationCopy;}
-(id)draggingPasteboard{return self;}
-(NSArray*)readObjectsForClasses:(NSArray*)classes options:(NSDictionary*)options{
 assert([classes containsObject:NSURL.class]&&[options[NSPasteboardURLReadingFileURLsOnlyKey] boolValue]);
 assert([options[NSPasteboardURLReadingContentsConformToTypesKey] containsObject:UTTypeAudio.identifier]);
 return self.pasteboardItems;
}
@end

static void checkAudioDrop(NSString *path){
 auto reset=[](){
  finishOperation(beginOperation(@{@"op":@"project-new",@"revision":revision(),@"discard":@YES}));
 };
 reset();
 auto before=engine.project.document;
 auto place=[&](NSString *file){
  return @{@"op":@"regions-place-new",@"revision":revision(),@"path":file,@"startFrame":@12000};
 };
 rejected(place([path stringByAppendingPathExtension:@"missing"]),@"media_error");
 auto pending=beginOperation(place(path));
 dispatch_async(dispatch_get_main_queue(),^{assert(loadingSamples);changed(@"Concurrent edit");});
 assert([finishOperation(pending,false)[@"code"] isEqual:@"conflict"]);
 assert([engine.project.document isEqual:before]&&!engine.project.arrangement&&!history.undo.count);
 finishOperation(beginOperation(place(path)));
 auto populated=engine.project.document;
 NSString *key=engine.project.selected;
 auto asset=engine.current()->regions.sources[path];
 assert(asset&&engine.current()->audioLane&&history.undo.count==1&&engine.project.arrangement);
 assert([trackState(key)[@"regions"][0][@"startFrame"] intValue]==12000);
 assert([[RelayProject read:populated].document isEqual:populated]);
 auto undo=[](){success(@{@"op":@"project-undo",@"revision":revision()});};
 undo();
 assert([engine.project.document isEqual:before]&&!engine.project.arrangement&&!engine.voices.size());
 success(@{@"op":@"project-redo",@"revision":revision()});
 assert([engine.project.document isEqual:populated]&&engine.current()->regions.sources[path]==asset);
 finishOperation(beginOperation(place(path)));
 assert(engine.voices.size()==2&&engine.current()->regions.sources[path]==asset);
 undo();assert([engine.project.document isEqual:populated]);

 [ruler setViewport:Timeline{3840,3840}];
 auto point=[](double tick,CGFloat y){return NSMakePoint(Layout::sidebar+ruler.laneWidth*tick/3840.,y);};
 auto on=audioDropAt(point(550,15),0),free=audioDropAt(point(550,15),NSEventModifierFlagCommand);
 BeatClock clock{rate,double(engine.project.bpm)};
 assert(on&&[on->track isEqual:key]&&on->frame==clock.frame(3840+480));
 assert(free&&free->frame==clock.frame(3840+550));
 assert(!audioDropAt(NSMakePoint(10,15),0));
 [ruler setViewport:Timeline{0,3840}];
 assert(!audioDropAt(point(960,15),0)); // occupied
 success(@{@"op":@"midi-add",@"revision":revision()});
 assert(!audioDropAt(point(720,Layout::row+15),0));
 undo();
 auto drag=[FileDragFixture new];
 id<NSDraggingInfo> sender=(id)drag;
 auto enter=[&](CGFloat y){
  drag.draggingLocation=[scroll.documentView convertPoint:point(2880,y) toView:nil];
  return [scroll.documentView draggingEntered:sender];
 };
 auto url=[NSURL fileURLWithPath:path];
 drag.pasteboardItems=@[url,url];assert(enter(12)==NSDragOperationNone);
 drag.pasteboardItems=@[url];assert(enter(12)==NSDragOperationCopy);
 changed(@"Intervening edit");
 assert(![scroll.documentView performDragOperation:sender]&&!loadingSamples);
 auto drop=[&](CGFloat y){
  assert(enter(y)==NSDragOperationCopy);
  assert([scroll.documentView performDragOperation:sender]&&loadingSamples);
  NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:10];
  while(loadingSamples){
   assert([limit timeIntervalSinceNow]>0);
   [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
  }
 };
 drop(12);
 assert(engine.voices.size()==1&&[trackState(key)[@"regions"] count]==2);
 assert([trackState(key)[@"regions"][1][@"startFrame"] intValue]==clock.frame(2880));
 undo();assert([engine.project.document isEqual:populated]);
 drop(Layout::row+12);
 assert(engine.voices.size()==2&&engine.current()->audioLane&&engine.current()->regions.spans.size()==1);
 auto pair=engine.project.document;
 auto lane=scroll.rows[0].wave;
 auto dragClip=[&](double from,double to,NSEventModifierFlags flags){
  auto mouse=[&](NSEventType type,unsigned row,double tick){
   auto p=[scroll.rows[row].wave convertPoint:NSMakePoint(tick*ruler.laneWidth/3840.,22) toView:nil];
   return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0
     windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  };
  [lane mouseDown:mouse(NSEventTypeLeftMouseDown,0,from)];
  [lane mouseDragged:mouse(NSEventTypeLeftMouseDragged,1,to)];
  [lane mouseUp:mouse(NSEventTypeLeftMouseUp,1,to)];
 };
 [ruler setViewport:Timeline{0,3840}];
 auto n=history.undo.count;
 dragClip(960,960,0);
 assert(history.undo.count==n+1&&engine.voices[0]->regions.spans.empty());
 assert(engine.voices[1]->regions.spans.size()==2&&engine.voices[1]->regions.spans[0].start==12000);
 undo();assert([engine.project.document isEqual:pair]);
 dragClip(960,960,NSEventModifierFlagOption);
 assert(history.undo.count==n+1&&engine.voices[0]->regions.spans.size()==1&&engine.voices[1]->regions.spans.size()==2);
 undo();assert([engine.project.document isEqual:pair]);
 undo();assert([engine.project.document isEqual:populated]);
 reset();
 puts("PASS: Finder audio placement, revision conflict, snap, collision, shared media and atomic track history");
}
