// Actual AppKit targets in an offscreen window. No output device or host IPC.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
#include <chrono>

static RelayButton *findKey(NSView *parent,RelayKey role,int tag=-1){
 for(NSView *child in parent.subviews){
  if([child isKindOfClass:RelayButton.class]){
   auto key=(RelayButton*)child;
   if(key.role==role&&(tag<0||key.tag==tag))return key;
  }
  if(auto key=findKey(child,role,tag))return key;
 }
 return nil;
}
static void press(RelayButton *key){
 assert(key);
 if(key.role!=RelayKey::Action)[key setNextState];
 assert([NSApp sendAction:key.action to:key.target from:key]);
}
// Force newly exposed lanes through the actual Retina page cache while
// transport time advances. This runs without a device or a visible window.
@interface RetinaTestLane:ClipLane
@property unsigned paints;
@end
@implementation RetinaTestLane
-(void)paintPage:(CGFloat)scale at:(double)tick{
 self.paints++;
 [super paintPage:scale at:tick];
}
@end

static void scrollPlayback(){
 auto rows=scroll.documentView;
 NSMutableArray<RetinaTestLane*> *lanes=[NSMutableArray array];
 for(TrackStrip *strip in scroll.rows){
  auto lane=[[RetinaTestLane alloc]initWithFrame:strip.wave.frame];
  lane.index=strip.wave.index;
  [strip replaceSubview:strip.wave with:lane];
  strip.wave=lane;
  [lanes addObject:lane];
  auto &track=*engine.voices[lane.index];
  track.playing=true;
  auto &pcm=track.sample.pcm;
  pcm.resize(2*720000);
  for(size_t i=0;i<pcm.size();i++)pcm[i]=(i&2)?.85f:-.85f;
  track.sample.waveform.build(pcm);
 }
 assert(lanes.count==8);
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(nullptr,Layout::lane*2,Layout::row*2,8,0,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);assert(ctx);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 CGContextScaleCTM(ctx,2,2);
 requestTransport(RelayKey::Stop);
 requestTransport(RelayKey::Play);
 // Selection stays visible as cached tiles scroll under it during playback.
 rangeGesture([engine.project.tracks valueForKey:@"id"],3840,15360,240);
 double height=NSHeight(rows.bounds)-NSHeight(scroll.documentVisibleRect);
 assert(height>0);
 double worst=0;
 for(int step=0;step<=64;step++){@autoreleasepool{
  auto start=CACurrentMediaTime();
  engine.transport.advance(512);
  [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
  [scroll.contentView scrollToPoint:NSMakePoint(0,height*(32-abs(step-32))/32)];
  auto visible=scroll.documentVisibleRect;
  assert(visible.origin.x==0);
  for(RetinaTestLane *lane in lanes)
   if(NSIntersectsRect(lane.superview.frame,visible))[lane drawRect:lane.bounds];
  CGContextFlush(ctx);
  worst=std::max(worst,1000*(CACurrentMediaTime()-start));
 }}
 for(RetinaTestLane *lane in lanes)assert(lane.paints==1);
 // Grid changes refresh the underlay without rasterizing the audio again.
 setArrangementGrid({120,true});
 for(RetinaTestLane *lane in lanes){
  [lane drawRect:lane.bounds];
  assert(lane.paints==1);
 }
 setArrangementGrid({});
 assert(!scroll.hasVerticalScroller&&!scroll.hasHorizontalScroller);
 auto wheel=[](int x,int y){
  auto cg=CGEventCreateScrollWheelEvent(nullptr,kCGScrollEventUnitPixel,2,y,x);
  CGEventSetFlags(cg,0); // Isolate the synthetic wheel from held Shift or Option.
  [scroll scrollWheel:[NSEvent eventWithCGEvent:cg]];
  CFRelease(cg);
 };
 auto rev=documentRevision;
 auto selected=engine.selected();
 [scroll.contentView scrollToPoint:NSZeroPoint];
 wheel(0,-42);
 auto before=scroll.documentVisibleRect;
 assert(before.origin.y>0&&before.origin.x==0);
 wheel(-71,0);
 double origin=ruler.first;
 assert(origin>0&&origin<Timeline::span);
 [ruler showTick:3*Timeline::span force:NO];
 assert(ruler.first==origin&&NSEqualRects(before,scroll.documentVisibleRect));
 for(RetinaTestLane *lane in lanes)assert(lane.first==origin);
 for(int i=0;i<40;i++){
  [ruler panPoints:2];
  for(RetinaTestLane *lane in lanes)[lane drawRect:lane.bounds];
 }
 for(RetinaTestLane *lane in lanes)assert(lane.paints==2);
 assert(rangeSelection&&engine.transport.running());
 clearRange();
 [ruler panPoints:-2000];
 assert(!ruler.first&&rev==documentRevision&&selected==engine.selected());
 puts("PASS: independent wheel axes, pinned strips, free pan, no playback paging or repeated rasterization");
 auto zoom=[](int tag){
  for(NSButton *key in mainWindow.contentView.subviews)
   if([key isKindOfClass:NSButton.class]&&key.action==@selector(zoomControl:)&&key.tag==tag){
    assert([NSApp sendAction:key.action to:key.target from:key]);
    return;
   }
  assert(false);
 };
 auto tick=engine.transport.position();
 zoom(0);
 double full=ceil(BeatClock{rate,double(engine.transport.bpm())}.tick(720000));
 assert(ruler.first==0&&ruler.duration==full);
 auto sampleLane=lanes[0];
 assert(![sampleLane pageIsCurrent]);
 [sampleLane drawRect:sampleLane.bounds];
 assert([sampleLane pageIsCurrent]&&sampleLane.paints==3);
 zoom(1);
 assert(ruler.duration==round(full/2)&&ruler.first==(full-ruler.duration)/2);
 assert(![sampleLane pageIsCurrent]);
 zoom(-1);
 assert(std::abs(ruler.duration-full)<=1);
 for(RetinaTestLane *lane in lanes)assert(lane.duration==ruler.duration);
 assert(rev==documentRevision&&selected==engine.selected()&&engine.transport.position()==tick);
 assert(NSEqualRects(before,scroll.documentVisibleRect));
 [ruler setViewport:Timeline{}];
 puts("PASS: fit, zoom, tile invalidation, selection, scroll and transport isolation");
 // Eight one-bar loops have identical content and seam shading every page.
 changeTempo(120);
 for(RetinaTestLane *lane in lanes){
  auto &track=*engine.voices[lane.index];
  track.sample.pcm.resize(2*unsigned(rate*2));
  track.sample.waveform.build(track.sample.pcm);
  ++track.laneRevision;
  lane.first=0;[lane drawRect:lane.bounds];
  lane.paints=0;
 }
 double start=CACurrentMediaTime();
 for(int page=1;page<=16;page++){@autoreleasepool{
  for(RetinaTestLane *lane in lanes){
   lane.first=Timeline::span*page;
   if(![lane pageIsCurrent])[lane drawRect:lane.bounds];
  }
  CGContextFlush(ctx);
 }}
 printf("Eight finite sources, mean page turn %.3f ms\n",1000*(CACurrentMediaTime()-start)/16);
 // One source tile and one reusable empty grid after the source ends.
 for(RetinaTestLane *lane in lanes)assert(lane.paints==1);
 auto lane=lanes[0];
 lane.first=BeatClock::bar;
 assert([lane pageIsCurrent]);
 auto &track=*engine.voices[0];
 assert(hitsSource(track,0)&&!hitsSource(track,Timeline::span));
 lane.first=2*Timeline::span;
 auto setPattern=[](int bars,BOOL loop){
  engine.updateTrack(0,@{@"clip":@{@"notes":@[@{@"key":@48,@"tick":@0,@"duration":@1,@"velocity":@1}],
                                   @"bars":@(bars),@"loop":@(loop),@"enabled":@YES}});
 };
 setPattern(3,NO);assert(![lane pageIsCurrent]);
 setPattern(2,NO);assert(![lane pageIsCurrent]);
 engine.updateTrack(0,@{@"clip":NSNull.null});
 [NSGraphicsContext restoreGraphicsState];CGContextRelease(ctx);
 printf("PASS: 65 playback scroll steps, one rasterization per exposed lane. Worst step %.2f ms\n",worst);
}

// Replacing a session recreates every engine track, even when the saved
// track IDs and lane revisions match. Time only the main-thread view work.
static void projectRefresh(unsigned count){
 RelayProject *next=[RelayProject new];
 for(unsigned i=0;i<count;i++)[next add:@"offline.wav" kind:@"sample"];
 std::vector<double> times;
 for(int trial=0;trial<11;trial++){@autoreleasepool{
  SampleBatch samples(count);
  for(auto &sample:samples){
   sample.pcm.resize(2048);
   sample.waveform.build(sample.pcm);
  }
  engine.replaceProject(next,&samples);
  double start=CACurrentMediaTime();
  [studio refresh];
  double elapsed=1000*(CACurrentMediaTime()-start);
  if(trial)times.push_back(elapsed);
  else printf("%u strips, initial refresh %.3f ms\n",count,elapsed);
  assert(scroll.rows.count==count);
 }}
 std::sort(times.begin(),times.end());
 printf("%u strips, reload median %.3f ms\n",count,(times[4]+times[5])/2);
 if(count==32){
  auto rows=scroll.documentView;
  assert(!findKey(rows,RelayKey::Mute,0));
  assert(findKey(rows,RelayKey::Mute,62));
  [scroll.contentView scrollToPoint:NSZeroPoint];
  auto first=findKey(rows,RelayKey::Mute,0);
  press(first);
  assert(engine.voices[0]->mix.mute&&!engine.voices[31]->mix.mute);
  auto size=scroll.rows[0].subviews.count;
  [rows scrollRectToVisible:scroll.rows.lastObject.frame];
  [rows scrollRectToVisible:scroll.rows[0].frame];
  assert(findKey(rows,RelayKey::Mute,0)==first&&first.state);
  assert(scroll.rows[0].subviews.count==size);
  auto original=mainWindow.contentView.bounds.size;
  auto oldRevision=documentRevision;
  std::vector<double> steps;
  for(int i=0;i<40;i++){
   auto start=CACurrentMediaTime();
   [mainWindow setContentSize:NSMakeSize(original.width+(i%2?0:80),original.height)];
   steps.push_back(1000*(CACurrentMediaTime()-start));
   assert(scroll.rows.lastObject.wave.bounds.size.width==ruler.laneWidth);
  }
  assert(documentRevision==oldRevision);
  std::sort(steps.begin(),steps.end());
  printf("32 strips, offscreen resize layout median %.3f ms, maximum %.3f ms\n",steps[20],steps.back());
  puts("PASS: first exposure binds the correct controls and scrollback reuses them");
 }
}

static void presentationControls(){
 auto rev=documentRevision,port=input.selected.load();
 auto position=engine.transport.position();
 auto original=scroll.documentVisibleRect;
 auto selected=engine.project.selected;
 NSString *name=engine.project.tracks[0][@"name"];
 NSString *id0=engine.project.tracks[0][@"id"];
 NSDictionary *state=desktopCommand(@{@"op":@"ui",@"action":@"state"});
 assert([state[@"tracks"] count]==8&&[state[@"editor"] isEqual:@"sampler"]);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"reveal",@"track":name})[@"code"] isEqual:@"ambiguous"]);
 NSDictionary *target=desktopCommand(@{@"op":@"ui",@"action":@"zoom",@"tick":@3840,@"span":@5760,@"track":id0,@"align":@"top"});
 assert([target[@"tracks"][0][@"visible"] boolValue]&&ruler.first==3840&&ruler.duration==5760);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"zoom",@"tick":@0,@"span":@0})[@"error"] length]);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"fit",@"revision":@"old"})[@"code"] isEqual:@"conflict"]);
 assert(ruler.first==3840&&ruler.duration==5760);
 assert(NSMaxY(scroll.frame)==NSMinY(editorPanel.frame));
 press(devicesTab);
 assert(showingDevices()&&roll.hidden&&editorPanel.hidden&&devicesTab.state);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"state"})[@"editor"] isEqual:@"devices"]);
 press(closeEditor);assert(!showingDevices()&&roll.hidden&&editorPanel.hidden);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"editor",@"mode":@"devices"})[@"editor"] isEqual:@"devices"]);
 assert(NSMaxY(scroll.frame)==NSMinY(devicePanel.frame)&&!samplerTab.state&&!editorSwitch.state);
 NSDictionary *collapsed=desktopCommand(@{@"op":@"ui",@"action":@"editor",@"mode":@"closed"});
 assert(NSMaxY(scroll.frame)==NSHeight(mainWindow.contentView.bounds));
 assert(NSMaxY(editorPanel.frame)==NSHeight(mainWindow.contentView.bounds));
 assert([collapsed[@"editor"] isEqual:@"closed"]&&NSHeight(scroll.frame)>NSHeight(original));
 assert([desktopCommand(@{@"op":@"ui",@"action":@"editor",@"mode":@"sequencer"})[@"editor"] isEqual:@"sequencer"]);
 assert([desktopCommand(@{@"op":@"ui",@"action":@"editor",@"mode":@"sampler"})[@"editor"] isEqual:@"sampler"]);
 NSDictionary *detail=desktopCommand(@{@"op":@"ui",@"action":@"waveform",@"mode":@"range",@"start":@10,@"count":@100});
 assert([detail[@"waveform"][@"count"] intValue]==100);
 desktopCommand(@{@"op":@"ui",@"action":@"waveform",@"mode":@"full"});
 desktopCommand(@{@"op":@"ui",@"action":@"follow",@"mode":@"on"});
 [ruler showTick:12000 force:NO];
 assert(ruler.first==9120);
 [ruler panPoints:1];assert(!ruler.following);
 assert(documentRevision==rev&&input.selected.load()==port&&engine.transport.position()==position);
 assert([engine.project.selected isEqual:selected]);
 [ruler setViewport:Timeline{}];scrollTracks(original.origin.y);
 puts("PASS: presentation commands preserve transport, revision and MIDI routing");
}

static void presentationMotion(){
 auto rev=documentRevision;
 auto port=input.selected.load();
 auto original=scroll.documentVisibleRect;
 auto track=engine.project.tracks[0];
 NSDictionary *zoom=@{@"op":@"ui",@"action":@"zoom",@"tick":@15360,@"span":@7680,
                       @"track":track[@"id"],@"align":@"top",@"duration":@1000,@"ease":@"linear"};
 NSString *token=desktopCommand(zoom)[@"operation"];
 assert(token&&motions.size()==1);
 double start=motions.front().start;
 NSDictionary *wave=@{@"op":@"ui",@"action":@"waveform",@"mode":@"attack",@"duration":@500};
 NSString *other=desktopCommand(wave)[@"operation"];
 assert(other&&motions.size()==2);
 advanceMotions(start+.5,0);
 assert(interpolatingScale&&ruler.first==7680&&ruler.duration==19200);
 assert([desktopCommand(@{@"op":@"operation",@"operation":token})[@"status"] isEqual:@"pending"]);
 advanceMotions(start+1,0);
 assert(!interpolatingScale&&motions.empty()&&ruler.first==15360&&ruler.duration==7680);
 assert([editorPanel visibleFrames].count==800);
 assert([motionReceipt(token)[@"status"] isEqual:@"succeeded"]);
 token=desktopCommand(zoom)[@"operation"];
 desktopCommand(@{@"op":@"ui",@"action":@"fit"});
 assert([motionReceipt(token)[@"status"] isEqual:@"cancelled"]);
 token=desktopCommand(zoom)[@"operation"];
 assert([desktopCommand(@{@"op":@"ui",@"action":@"fit",@"duration":@(-1)})[@"error"] length]);
 assert(motions.size()==1);
 [ruler panPoints:5];
 assert([motionReceipt(token)[@"status"] isEqual:@"cancelled"]);
 engine.transport.play();
 NSDictionary *beat=@{@"op":@"ui",@"action":@"pan",@"tick":@6000,@"beats":@2};
 token=desktopCommand(beat)[@"operation"];
 assert(token&&motions.size()==1);
 double first=ruler.first;
 double middle=motions[0].start+motions[0].timing.length/2;
 engine.transport.pause();
 advanceMotions(start+10,middle);advanceMotions(start+20,middle);
 assert(std::abs(ruler.first-(first+6000)/2)<.01);
 engine.transport.stop();advanceMotions(start+21,0);
 assert([motionReceipt(token)[@"status"] isEqual:@"cancelled"]);
 assert(input.selected.load()==port&&documentRevision==rev);
 desktopCommand(@{@"op":@"ui",@"action":@"waveform",@"mode":@"full"});
 [ruler setViewport:Timeline{}];scrollTracks(original.origin.y);
 puts("PASS: coordinated UI motion, independent waveform, supersession, manual override, beat pause and rewind");
}

static void space(BOOL repeat=NO,NSEventModifierFlags flags=0){
  [mainWindow sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
    modifierFlags:flags timestamp:0 windowNumber:mainWindow.windowNumber context:nil
    characters:@" " charactersIgnoringModifiers:@" " isARepeat:repeat keyCode:49]];
}

static void checkRulerSeek(){
 auto before=engine.project.selected;
 auto revision=documentRevision;
 [ruler setViewport:Timeline{3840,7680}];
 auto mouse=[](NSEventType type,double fraction,NSEventModifierFlags flags=0){
  auto p=[ruler convertPoint:NSMakePoint(Layout::sidebar+fraction*Layout::lane,12) toView:nil];
  return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0 windowNumber:mainWindow.windowNumber
           context:nil eventNumber:0 clickCount:1 pressure:1];
 };
 [ruler mouseDown:mouse(NSEventTypeLeftMouseDown,.505)];
 [ruler mouseUp:mouse(NSEventTypeLeftMouseUp,.505)];
 BeatClock clock{rate,double(engine.transport.bpm())};
 assert(!engine.transport.running()&&engine.transport.position()==clock.frame(7680));
 engine.transport.play();
 assert(engine.transport.advance(512).start==clock.frame(7680));
 [ruler mouseDown:mouse(NSEventTypeLeftMouseDown,.26,NSEventModifierFlagCommand)];
 [ruler mouseUp:mouse(NSEventTypeLeftMouseUp,.26,NSEventModifierFlagCommand)];
 auto jump=engine.transport.advance(512);
 assert(jump.running&&jump.rewind&&jump.start==uint64_t(llround((3840+.26*7680)*clock.framesPerTick())));
 auto pos=engine.transport.position();
 [ruler mouseDown:mouse(NSEventTypeLeftMouseDown,.5)];
 [ruler mouseDragged:mouse(NSEventTypeLeftMouseDragged,.4)];
 [ruler mouseUp:mouse(NSEventTypeLeftMouseUp,.4)];
 assert(ruler.first>3840&&engine.transport.position()==pos);
 engine.transport.pause();
 NSDictionary *receipt=desktopCommand(@{@"op":@"seek",@"tick":@15360});
 assert([receipt[@"bar"] intValue]==5&&!engine.transport.running());
 assert(desktopCommand(@{@"op":@"seek",@"tick":@(-1)})[@"error"]);
 assert(revision==documentRevision&&[before isEqual:engine.project.selected]);
 engine.transport.stop();engine.transport.advance(512);
 [ruler setViewport:Timeline{}];
 puts("PASS: ruler seek, free click, play, pan isolation and paused CLI seek");
}
static void checkMidiGestures(){
 auto before=engine.project.document;
 unsigned i=unsigned(engine.selected());
 auto lane=scroll.rows[i].wave;
 [ruler setViewport:Timeline{}];
 auto event=[&](NSEventType type,double bar,int clicks=1,NSEventModifierFlags flags=0){
  auto p=[lane convertPoint:NSMakePoint(bar*Layout::lane/8.,42) toView:nil];
  return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0
   windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:clicks pressure:1];
 };
 auto parts=[&]()->NSArray*{return engine.project.tracks[i][@"clip"][@"placements"];};
 auto choose=[&](double bar,NSString *title){
  auto menu=[lane menuForEvent:event(NSEventTypeRightMouseDown,bar)];
  auto item=[menu itemWithTitle:title];assert(item);
  [lane midiAction:item];
 };
 choose(1,@"New MIDI Clip Here");
 assert(parts().count==1&&[parts()[0][@"startTick"] unsignedIntValue]==3840);
 choose(1.5,@"Duplicate MIDI Clip");
 assert(parts().count==2&&[parts()[1][@"startTick"] unsignedIntValue]==7680);
 auto rev=documentRevision;
 [lane mouseDown:event(NSEventTypeLeftMouseDown,1.25,1,NSEventModifierFlagShift)];
 [lane mouseDragged:event(NSEventTypeLeftMouseDragged,2.25,1,NSEventModifierFlagShift)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,2.25,1,NSEventModifierFlagShift)];
 assert(rangeSelection&&documentRevision==rev);
 [lane mouseDown:event(NSEventTypeLeftMouseDown,1.7)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,1.7)];
 assert(!rangeSelection);
 BeatClock clock{rate,double(engine.transport.bpm())};
 assert(!engine.transport.position());
 press(findKey(mainWindow.contentView,RelayKey::Play));
 assert(engine.transport.advance(128).start==clock.frame(3840));
 space();space();
 assert(engine.transport.advance(128).start==clock.frame(3840));
 space();
 // Extend the second placement by dragging its right edge, then click
 // within the repetition. Playback cues the placement start.
 [lane mouseDown:event(NSEventTypeLeftMouseDown,2.98)];
 [lane mouseDragged:event(NSEventTypeLeftMouseDragged,3.98)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,3.98)];
 assert(midiDurationTicks(parts()[1])==7680);
 [lane mouseDown:event(NSEventTypeLeftMouseDown,3.5)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,3.5)];
 space();
 assert(engine.transport.advance(128).start==clock.frame(7680));
 space();
 choose(3.5,@"Reset MIDI Length");
 assert(!parts()[1][@"durationTicks"]);
 auto paused=engine.transport.position();
 [lane mouseDown:event(NSEventTypeLeftMouseDown,2.5)];
 [lane mouseDragged:event(NSEventTypeLeftMouseDragged,4.5)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,4.5)];
 assert([parts()[1][@"startTick"] unsignedIntValue]==15360);
 assert(engine.transport.position()==paused);
 space();
 assert(engine.transport.advance(128).start==clock.frame(15360));
 requestTransport(RelayKey::Stop);engine.transport.advance(128);
 [lane mouseDown:event(NSEventTypeLeftMouseDown,4.5,2)];
 assert(!roll.hidden&&[[roll boundPlacement][@"id"] isEqual:parts()[1][@"id"]]);
 NSMutableDictionary *edit=[[roll boundPlacement] mutableCopy];
 edit[@"enabled"]=@NO;
 [roll commit:edit index:-1];
 assert([parts()[0][@"enabled"] boolValue]&&![parts()[1][@"enabled"] boolValue]);
 auto menu=[lane menuForEvent:event(NSEventTypeRightMouseDown,1.5)];
 assert(clipCue.frame()==clock.frame(3840));
 [lane midiAction:[menu itemWithTitle:@"Delete MIDI Clip"]];
 assert(!clipCue.frame());
 assert(parts().count==1);
 auto deleted=engine.project.document;
 [studio undoArrangement:nil];assert(parts().count==2);
 [studio redoArrangement:nil];assert([deleted isEqual:engine.project.document]);
 [lane mouseDown:event(NSEventTypeLeftMouseDown,4.3)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,4.3)];
 assert(clipCue.frame()==clock.frame(15360));
 auto row=engine.project.tracks[i];
 NSDictionary *response=desktopCommand(@{@"op":@"clip-set",@"track":row[@"id"],@"revision":engine.voices[i]->revision,@"clip":row[@"clip"]});
 assert(!response[@"error"]&&!clipCue.frame());
 // A compact source is immediately selectable and draggable. Reading and
 // cueing preserve the original shape, as does undo after the first move.
 auto compact=@{@"notes":@[@{@"key":@60,@"duration":@20,@"tick":@0,@"velocity":@80}],
                @"bars":@1,@"loop":@NO,@"enabled":@YES};
 response=desktopCommand(@{@"op":@"clip-set",@"track":row[@"id"],@"revision":engine.voices[i]->revision,@"clip":compact});
 assert(!response[@"error"]&&!parts());
 [lane mouseDown:event(NSEventTypeLeftMouseDown,.5)];
 assert(clipCue.frame()==0&&[[roll boundPlacement][@"id"] isEqual:@"original"]&&!parts());
 [lane mouseDragged:event(NSEventTypeLeftMouseDragged,1.5)];
 [lane mouseUp:event(NSEventTypeLeftMouseUp,1.5)];
 assert(parts().count==1&&clipCue.frame()==clock.frame(3840));
 [studio undoArrangement:nil];
 assert([engine.project.tracks[i][@"clip"] isEqual:compact]&&clipCue.frame()==0);
 while(history.undo.count)[studio undoArrangement:nil];
 assert([before isEqual:engine.project.document]);
 presentEditor(false);dirty=NO;mainWindow.documentEdited=NO;
 puts("PASS: native MIDI insert, duplicate, drag, focused piano roll, delete and undo");
}
static void checkRegionRateCue(){
 // Programmatic selection does not move keyboard focus. The document
 // uses 44.1 kHz and this device renders at 48 kHz.
 assert(rate==48000);
 NSString *route=engine.project.selected;
 NSString *other=engine.project.tracks[2][@"id"];
 assert(![route isEqual:other]);
 auto original=engine.project.arrangement;
 engine.project.arrangement=linearArrangement(44100);
 assert(submitRegionEdit(@{@"action":@"add",@"id":@"r7680",@"track":other,
                           @"startFrame":@155647,@"lengthFrames":@1000},documentRevision));
 desktopCommand(@{@"op":@"seek",@"tick":@100});
 NSDictionary *result=desktopCommand(@{@"op":@"ui",@"action":@"region",@"track":other,@"region":@"r7680"});
 assert(!result[@"error"]&&[engine.project.selected isEqual:route]);
 auto before=engine.transport.position();
 assert(before<169412);
 space();
 assert(engine.transport.advance(128).start==169412);
 space();space();
 assert(engine.transport.advance(128).start==169412);
 requestTransport(RelayKey::Stop);
 desktopCommand(@{@"op":@"play"});
 assert(engine.transport.advance(128).start==169412);
 requestTransport(RelayKey::Stop);engine.transport.advance(128);
 [studio undoArrangement:nil];
 engine.project.arrangement=original;
 assert(!clipCue.frame());
 puts("PASS: programmatic clip selection, independent keyboard route, exact device-frame restart");
}
static void checkRangeGestures(){
 auto revision=documentRevision;
 auto before=engine.project.document;
 auto undo=history.undo.count,redo=history.redo.count;
 NSMenu *menu=[NSMenu new];addEditItems(menu);addRangeItems(menu);
 NSMenuItem *duplicate=[menu itemWithTitle:@"Duplicate"],*loop=[menu itemWithTitle:@"Loop Selection"],*clear=[menu itemWithTitle:@"Clear Range"];
 assert([duplicate.keyEquivalent isEqual:@"d"]&&[loop.keyEquivalent isEqual:@"l"]);
 assert([clear.keyEquivalent isEqual:@"\033"]&&!clear.keyEquivalentModifierMask);
 assert(![studio validateMenuItem:duplicate]&&[studio validateMenuItem:loop]);
 auto drag=[](unsigned from,int a,unsigned to,int b,NSEventModifierFlags flags,bool interrupt=false){
  auto source=scroll.rows[from].wave;
  auto event=[&](NSEventType type,unsigned i,int tick){
   auto p=[scroll.rows[i].wave convertPoint:NSMakePoint(Layout::lane*tick/3840.,25) toView:nil];
   return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0
      windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  };
  auto old=rangeSelection;
  [source mouseDown:event(NSEventTypeLeftMouseDown,from,a)];
  [source mouseDragged:event(NSEventTypeLeftMouseDragged,to,b)];
  assert(rangePreview&&old==rangeSelection);
  if(interrupt)rangeGesture(@[engine.project.tracks[1][@"id"]],10,20,0);
  [source mouseUp:event(NSEventTypeLeftMouseUp,to,b)];
  assert(!rangePreview&&rangeSelection);
 };
 // Start inside the audio clip. The ordinary drag path would move it.
 drag(0,710,2,1960,NSEventModifierFlagShift);
 NSArray *ids=[[engine.project.tracks subarrayWithRange:NSMakeRange(0,3)] valueForKey:@"id"];
 assert([rangeSelection[@"tracks"] isEqual:ids]);
 assert([rangeSelection[@"startTick"] intValue]==720&&[rangeSelection[@"endTick"] intValue]==1920);
 auto tint=scroll.rows[1].wave.subviews.lastObject;
 assert([tint isKindOfClass:Playhead.class]&&!tint.hidden&&![tint hitTest:NSZeroPoint]);
 assert([studio validateMenuItem:duplicate]&&[studio validateMenuItem:loop]);
 assert([duplicate.title isEqual:@"Duplicate Range"]&&editTarget().accepts(EditCommand::Delete));
 [ruler setViewport:Timeline{2400,3840}];assert(tint.hidden);
 [ruler setViewport:Timeline{0,3840}];assert(!tint.hidden);
 drag(2,2101,0,731,NSEventModifierFlagShift|NSEventModifierFlagCommand);
 assert([rangeSelection[@"tracks"] isEqual:ids]);
 assert([rangeSelection[@"startTick"] intValue]==731&&[rangeSelection[@"endTick"] intValue]==2101);
 drag(0,2800,0,2160,0,true);
 assert([rangeSelection[@"startTick"] intValue]==10&&[rangeSelection[@"endTick"] intValue]==20);
 drag(0,2800,0,2160,0);
 assert([rangeSelection[@"tracks"] count]==1&&[rangeSelection[@"startTick"] intValue]==2160&&tint.hidden);
 auto text=[[NSTextView alloc]initWithFrame:NSMakeRect(0,0,30,20)];
 [mainWindow.contentView addSubview:text];
 assert([mainWindow makeFirstResponder:text]);
 assert(![studio validateMenuItem:clear]&&![studio validateMenuItem:duplicate]&&![studio validateMenuItem:loop]);
 [mainWindow makeFirstResponder:nil];[text removeFromSuperview];
 assert([studio validateMenuItem:clear]);
 auto pressItem=[&](NSMenuItem *item,unsigned key){
  auto event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:item.keyEquivalentModifierMask
    timestamp:0 windowNumber:mainWindow.windowNumber context:nil characters:item.keyEquivalent
    charactersIgnoringModifiers:item.keyEquivalent isARepeat:NO keyCode:key];
  if(item==clear&&activeLoop())assert([mainWindow performKeyEquivalent:event]);
  else assert([menu performKeyEquivalent:event]);
 };
 pressItem(clear,53);
 assert(!rangeSelection&&!activeLoop()&&![studio validateMenuItem:clear]);
 assert(documentRevision==revision&&[engine.project.document isEqual:before]);
 assert(history.undo.count==undo&&history.redo.count==redo);
 drag(0,480,0,1440,NSEventModifierFlagShift);
 pressItem(loop,37);
 assert(activeLoop()&&!engine.transport.running()&&loopKey.state);
 requestTransport(RelayKey::Play);
 assert(engine.transport.running()&&engine.transport.advance(128).start==12000&&loopKey.state);
 assert([studio validateMenuItem:loop]&&loop.state==NSControlStateValueOn);
 pressItem(loop,37);
 assert(!activeLoop()&&rangeSelection);
 pressItem(loop,37);pressItem(clear,53);
 assert(!activeLoop()&&!rangeSelection&&documentRevision==revision);
 auto dragBrace=[](int a,int b,NSEventModifierFlags flags=0,bool interrupt=false){
  auto event=[&](NSEventType type,int tick){
   auto p=[ruler convertPoint:NSMakePoint(Layout::sidebar+Layout::lane*tick/3840.,3) toView:nil];
   return [NSEvent mouseEventWithType:type location:p modifierFlags:flags timestamp:0
      windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  };
  auto old=loopBrace;
  [ruler mouseDown:event(NSEventTypeLeftMouseDown,a)];
  [ruler mouseDragged:event(NSEventTypeLeftMouseDragged,b)];
  assert(old==loopBrace);
  if(interrupt)useBrace(loopBrace,false);
  [ruler mouseUp:event(NSEventTypeLeftMouseUp,b)];
 };
 auto pos=engine.transport.position();
 dragBrace(960,1432); // Disabled brace retains width and state.
 assert(!activeLoop()&&[loopBrace[@"startTick"] intValue]==960&&[loopBrace[@"endTick"] intValue]==1920);
 [studio toggleLoop:loopKey];
 assert(activeLoop()&&loopKey.state);
 dragBrace(960,474);
 dragBrace(1920,2055,NSEventModifierFlagCommand);
 assert([loopBrace[@"startTick"] intValue]==480&&[loopBrace[@"endTick"] intValue]==2055);
 dragBrace(1200,1440,0,true);
 assert(!activeLoop()&&[loopBrace[@"endTick"] intValue]==2055);
 dragBrace(3340,2410);
 assert(activeLoop()&&[loopBrace[@"startTick"] intValue]==2400&&[loopBrace[@"endTick"] intValue]==3360);
 assert(engine.transport.position()==pos&&documentRevision==revision&&engine.transport.running());
 [studio toggleLoop:loopKey];
 assert(!loopKey.state&&!activeLoop());
 puts("PASS: loop brace toggle, move, both edges, free timing, creation and stale drag");
 requestTransport(RelayKey::Stop);engine.transport.advance(128);
 drag(0,480,0,1440,NSEventModifierFlagShift);
 pressItem(duplicate,2);
 NSArray *regions=engine.project.tracks[0][@"regions"];
 assert(regions.count==2&&[regions[1][@"startFrame"] intValue]==36000);
 assert(documentRevision==revision+1&&history.undo.count==undo+1);
 assert([rangeSelection[@"startTick"] intValue]==1440);
 [studio undoArrangement:nil];assert([engine.project.document isEqual:before]);
 clearRange();
 puts("PASS: cross-track snap, reverse free timing, gap drag, zoom, stale selection, text focus, loop toggle, Escape and duplicate/undo");
}

static void checkWarpGestures(ClipLane *lane,NSString *track){
 auto initial=engine.project.document;
 NSUInteger undo=history.undo.count;
 auto wait=[](){
  double deadline=CACurrentMediaTime()+4;
  while(loadingSamples){
   assert(CACurrentMediaTime()<deadline);
   [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
  }
 };
 auto mouse=[&](NSEventType type,double frame,int clicks=1){
  NSPoint p=[lane convertPoint:NSMakePoint(frame*Layout::lane/96000.,55) toView:nil];
  return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:0 windowNumber:mainWindow.windowNumber
           context:nil eventNumber:0 clickCount:clicks pressure:1];
 };
 auto row=[]()->NSDictionary*{return [engine.project.tracks[0][@"regions"] lastObject];};
 auto toggle=[&](){
  NSMenuItem *item=[[lane menuForEvent:mouse(NSEventTypeRightMouseDown,60000)] itemWithTitle:@"Warp"];
  assert(item&&[NSApp sendAction:item.action to:item.target from:item]);wait();
 };
 NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 AudioWriter writer;
 assert(writer.start(path.fileSystemRepresentation,48000));
 float samples[1000]={.5f};
 for(unsigned i=0;i<24;++i)assert(writer.push(samples,samples,1000));
 assert(writer.finish());
 placeRegion(@{@"track":track,@"path":path,@"startFrame":@48000},^(NSException *e){assert(!e);});
 wait();
 assert([row()[@"source"] isEqual:path]);
 toggle();
 assert([row()[@"warp"][@"markers"] count]==2);
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,60000,2)];wait();
 assert([row()[@"warp"][@"markers"] count]==3);
 auto revision=documentRevision;
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,60000)];
 [lane mouseDragged:mouse(NSEventTypeLeftMouseDragged,65600)];
 assert(revision==documentRevision);
 [lane mouseUp:mouse(NSEventTypeLeftMouseUp,65600)];wait();
 assert(revision+1==documentRevision&&[row()[@"warp"][@"markers"][1][@"tick"] intValue]==720);
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,66000,2)];wait();
 assert([row()[@"warp"][@"markers"] count]==2);
 toggle();
 assert(!row()[@"warp"]&&[row()[@"lengthFrames"] intValue]==24000);
 while(history.undo.count>undo)[studio undoArrangement:nil];
 assert([engine.project.document isEqual:initial]);
 assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
 puts("PASS: Warp menu, insert, snap and commit once on mouse-up, remove marker, disable and undo");
}

static void checkRegionGestures(){
 NSString *route=engine.project.selected;
 NSString *track=engine.project.tracks[0][@"id"];
 assert(![route isEqual:track]);
 auto lane=scroll.rows[0].wave;
 auto strip=scroll.rows[0];
 [strip prepareControls];
 auto source=findKey(strip,RelayKey::Action,0);
 auto name=findKey(strip,RelayKey::Track,0);
 assert(source&&name&&!source.hidden);
 NSRect originalName=name.frame;
 assert(NSMaxX(strip.meter.frame)<NSMinX(lane.frame)&&NSHeight(strip.meter.frame)>NSWidth(strip.meter.frame));
 assert(NSMaxX(lane.frame)==NSWidth(strip.bounds));
 for(NSView *view in strip.subviews)if(view!=lane)assert(NSMaxX(view.frame)<=NSMinX(lane.frame));
 assert(NSHeight(lane.frame)==NSHeight(strip.bounds));
 auto initial=engine.project.document;
 auto action=@{@"action":@"add",@"track":track,@"id":@"a",@"startFrame":@12000,@"lengthFrames":@24000};
 assert(submitRegionEdit(action,documentRevision));
 assert(source.hidden&&NSWidth(name.frame)>NSWidth(originalName)&&NSMaxY(name.frame)<=NSMinY(mixerFace(0)));
 assert(arrangementLength()==1440);
 [ruler zoomControl:nil];
 assert(lane.duration==1440);
 [ruler setViewport:Timeline{0,3840}];
 checkRangeGestures();
 auto mouse=[&](NSEventType type,double frame,int clicks=1){
  NSPoint pt=[lane convertPoint:NSMakePoint(frame*Layout::lane/96000.,35) toView:nil];
  return [NSEvent mouseEventWithType:type location:pt modifierFlags:0 timestamp:0 windowNumber:mainWindow.windowNumber
           context:nil eventNumber:0 clickCount:clicks pressure:1];
 };
 auto click=[&](double frame){
  [lane mouseDown:mouse(NSEventTypeLeftMouseDown,frame)];
  [lane mouseUp:mouse(NSEventTypeLeftMouseUp,frame)];
 };
 auto revision=documentRevision;
 click(20000);
 assert(!engine.transport.position()&&!engine.transport.running());
 press(findKey(mainWindow.contentView,RelayKey::Play));
 assert(engine.transport.advance(128).start==12000);
 space();space();
 assert(engine.transport.advance(128).start==12000);
 space();
 space(NO,NSEventModifierFlagShift);
 assert(engine.transport.advance(128).start==12128);
 space();space();
 assert(engine.transport.advance(128).start==12000);
 // The former second cycle is empty. Clicking it cannot cue a phantom copy.
 [ruler setViewport:Timeline{3840,3840}];
 click(24000);
 assert(engine.transport.advance(128).start==12128);
 assert(documentRevision==revision&&[engine.project.selected isEqual:route]);
 assert(!regionSelection&&!clipCue.frame());
 [ruler setViewport:Timeline{0,3840}];
 space();click(26000);
 desktopCommand(@{@"op":@"seek",@"tick":@4800});
 space();
 assert(engine.transport.advance(128).start==120000);
 requestTransport(RelayKey::Stop);engine.transport.advance(128);
 [ruler setViewport:Timeline{0,3840}];
 auto drag=[&](double from,double to){
  [lane mouseDown:mouse(NSEventTypeLeftMouseDown,from)];
  [lane mouseDragged:mouse(NSEventTypeLeftMouseDragged,to)];
  [lane mouseUp:mouse(NSEventTypeLeftMouseUp,to)];
 };
 auto rows=[&]()->NSArray*{return engine.project.tracks[0][@"regions"];};
 auto raster=laneBitmap(lane.bounds.size,2,[&]{[lane paintPage:2 at:0];});
 auto pixels=CGDataProviderCopyData(CGImageGetDataProvider(raster));
 auto alpha=[&](unsigned x){return CFDataGetBytePtr(pixels)[60*CGImageGetBytesPerRow(raster)+4*x+3];};
 // Sample inside the gaps, clear of the beat-grid lines.
 auto pixel=[&](unsigned frame){return unsigned(round(CGImageGetWidth(raster)*frame/96000.));};
 assert(alpha(pixel(5300))==0&&alpha(pixel(23000))==255&&alpha(pixel(41000))==0);
 CFRelease(pixels);CGImageRelease(raster);
 drag(24000,35700);
 assert(!engine.transport.position());
 assert([rows()[0][@"startFrame"] intValue]==24000);
 drag(24100,30100);
 assert([rows()[0][@"sourceOffsetFrames"] intValue]==6000);
 drag(47900,41900);
 assert([rows()[0][@"lengthFrames"] intValue]==12000);
 space();
 assert(engine.transport.advance(128).start==30000);
 requestTransport(RelayKey::Stop);engine.transport.advance(128);
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,36000,2)];
 assert(rows().count==2&&[rows()[1][@"sourceOffsetFrames"] intValue]==12000);
 assert([regionSelection[@"region"] isEqual:@"a"]);
 auto colorActions=[lane menuForEvent:mouse(NSEventTypeRightMouseDown,33000)];
 assert([regionSelection[@"region"] isEqual:@"a"]&&clipCue.frame()==30000);
 ColorGrid *grid=(ColorGrid*)[colorActions itemAtIndex:1].view;
 assert([grid isKindOfClass:ColorGrid.class]);
 [grid apply:@"#112233"];
 assert([rows()[0][@"color"] isEqual:@"#112233"]&&!rows()[1][@"color"]);
 raster=laneBitmap(lane.bounds.size,2,[&]{[lane paintPage:2 at:0];});
 pixels=CGDataProviderCopyData(CGImageGetDataProvider(raster));
 for(unsigned x=pixel(36000)-3;x<=pixel(36000)+3;x++)assert(alpha(x)==255);
 // A short clip must still render a name when zoomed out.
 assert(submitRegionEdit(@{@"action":@"rename",@"track":track,@"region":@"a",
                           @"name":@"Afterglow extended take"},documentRevision));
 auto renamed=laneBitmap(lane.bounds.size,2,[&]{[lane paintPage:2 at:0];});
 auto renamedPixels=CGDataProviderCopyData(CGImageGetDataProvider(renamed));
 assert(!CFEqual(pixels,renamedPixels));
 CFRelease(renamedPixels);CGImageRelease(renamed);
 [studio undoArrangement:nil];
 CFRelease(pixels);CGImageRelease(raster);
 [studio undoArrangement:nil];
 assert(rows().count==2&&!rows()[0][@"color"]);
 [studio undoArrangement:nil];
 assert(rows().count==1);
 auto gapMenu=[lane menuForEvent:mouse(NSEventTypeRightMouseDown,60000)];
 NSDictionary *placement=[gapMenu itemWithTitle:@"Place Audio File Here…"].representedObject;
 assert([placement[@"edit"][@"startFrame"] unsignedIntValue]==60000);
 auto menu=[lane menuForEvent:mouse(NSEventTypeRightMouseDown,36000)];
 assert(![menu itemWithTitle:@"Place Audio File Here…"]);
 // Warp starts from the same stable region ID and revision as other menu edits.
 NSMenuItem *warp=[menu itemWithTitle:@"Warp"];
 assert(warp.target==lane&&warp.state==NSControlStateValueOff);
 assert([warp.representedObject[@"revision"] unsignedLongLongValue]==documentRevision);
 NSDictionary *fit=[[menu itemWithTitle:@"Fit to Bars"].submenu itemWithTitle:@"4 Bars"].representedObject[@"command"];
 assert([fit[@"op"] isEqual:@"region-warp"]&&[fit[@"track"] isEqual:track]&&
        [fit[@"region"] isEqual:@"a"]&&[fit[@"bars"] unsignedIntValue]==4);
 assert([menu itemWithTitle:@"Source BPM…"]&&[menu itemWithTitle:@"Warp Mode"].submenu.numberOfItems==3);
 assert(![gapMenu itemWithTitle:@"Warp"]);
 // An offset view after trimming still uses original source anchors.
 NSDictionary *row=@{@"sourceOffsetFrames":@400,@"lengthFrames":@3600,@"warp":@{@"renderFrames":@4000,@"ticks":@2000,
   @"markers":@[@{@"sourceFrame":@0,@"tick":@0},@{@"sourceFrame":@750,@"tick":@1000},@{@"sourceFrame":@3000,@"tick":@2000}]}};
 WarpUI::Geometry map(row);
 assert(map.hit(1598,3)==1&&map.hit(1596,3)==0&&map.hit(-400,3)==0&&map.hit(3600,3)==0);
 assert([map.toggle(1600,1) count]==2);
 WarpUI::Geometry hidden(@{@"sourceOffsetFrames":@2010,@"lengthFrames":@100,@"warp":row[@"warp"]});
 assert(!hidden.hit(0,30)&&!hidden.toggle(101,0));
 NSArray *added=map.toggle(600,0);
 assert([added[1][@"sourceFrame"] intValue]==375&&[added[1][@"tick"] intValue]==500);
 assert(!map.toggle(1600,0)&&!map.toggle(3600,0));
 checkWarpGestures(lane,track);
 menu=[lane menuForEvent:mouse(NSEventTypeRightMouseDown,36000)];
 [lane regionAction:[menu itemWithTitle:@"Duplicate into Next Gap"]];
 assert(rows().count==2);
 [lane regionAction:[[lane menuForEvent:mouse(NSEventTypeRightMouseDown,36000)] itemWithTitle:@"Delete Region"]];
 assert(rows().count==1&&!regionSelection&&!clipCue.frame());
 NSDictionary *result=desktopCommand(@{@"op":@"ui",@"action":@"region",@"track":track,@"region":rows()[0][@"id"]});
 assert([result[@"regionSelection"][@"track"] isEqual:track]&&[engine.project.selected isEqual:route]);
 while(history.undo.count)[studio undoArrangement:nil];
 assert([engine.project.document isEqual:initial]&&!engine.voices[0]->regions.active);
 assert(!source.hidden&&NSEqualRects(name.frame,originalName));
 [ruler setViewport:Timeline{}];dirty=NO;mainWindow.documentEdited=NO;
 puts("PASS: clip cue via Play and Space, linear regions, explicit seek override, uninterrupted selection");
 puts("PASS: region gaps, snapped drag, both trims, double-click split, menu duplicate/delete, undo and MIDI isolation");
}

// Use real menu items and AppKit target/action dispatch. No audio hardware.
static void deviceControls(){
 press(devicesTab);
 assert(showingDevices()&&devicesTab.state);
 DeviceInspector *panel=(DeviceInspector*)devicePanel;
 NSButton *sends=nil;
 for(NSView *v in panel.subviews)
  if([v isKindOfClass:NSButton.class]&&[(NSButton*)v action]==@selector(chooseSend:))sends=(NSButton*)v;
 assert(sends&&sends.target==panel&&[sendMenu(engine.project.selected) itemWithTitle:@"New Return Track…"]);
 auto wait=[](auto ready){
  NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
  while(!ready()){
   assert(deadline.timeIntervalSinceNow>0);
   [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
  }
 };
 wait([&]{return panel.catalogReady;});
 auto delay=[&]()->NSMenuItem*{
  for(NSMenuItem *item in panel.deviceMenu.itemArray){
   NSDictionary *component=item.representedObject[@"component"];
   if([component[@"manufacturer"] unsignedIntValue]==kAudioUnitManufacturer_Apple&&
      [component[@"subtype"] unsignedIntValue]==kAudioUnitSubType_Delay)return item;
  }
  return nil;
 };
 auto stale=delay();
 if(!stale){puts("SKIP: Apple delay unavailable for device inspector actions");return;}
 [studio focusRow:0];
 assert(showingDevices()&&engine.selected()==0);
 auto rev=documentRevision;
 assert([NSApp sendAction:stale.action to:stale.target from:stale]);
 assert(documentRevision==rev&&!fileOperationPending());
 auto order=[]()->NSArray*{return engine.project.tracks[0][@"inserts"];};
 for(unsigned i=1;i<=2;i++){
  NSMenuItem *item=delay();
  assert(item&&[NSApp sendAction:item.action to:item.target from:item]);
  wait([]{return !fileOperationPending();});
  assert(order().count==i);
 }
 // Two instances of the same effect must expose independent automation targets.
 press(automationKey);
 auto strip=scroll.rows[0];
 auto chooser=[strip parameterMenu];
 for(NSDictionary *device in order()){
  NSMenuItem *choice=nil;
  for(NSMenuItem *group in chooser.itemArray){
   auto first=group.submenu.itemArray.firstObject;
   if([first.representedObject[@"device"] isEqual:device[@"id"]])choice=first;
  }
  assert(choice&&[NSApp sendAction:choice.action to:choice.target from:choice]);
  assert([automationChoices[engine.project.tracks[0][@"id"]] isEqual:choice.representedObject]);
 }
 NSString *key=order()[0][@"id"];
 auto first=findKey(panel,RelayKey::Toggle,2);
 assert([first.identifier isEqual:key]&&!first.state);
 press(first);assert([order()[0][@"bypass"] boolValue]);
 press(findKey(panel,RelayKey::Action,1));
 assert([order()[1][@"id"] isEqual:key]&&[order()[1][@"bypass"] boolValue]);
 press(findKey(panel,RelayKey::Action,4));
 assert(order().count==1&&[order()[0][@"id"] isEqual:key]);
 assert(!automationChoices[engine.project.tracks[0][@"id"]]);
 press(automationKey);
 puts("PASS: duplicate AU parameter menus follow device identity and clear removed targets");
 [studio undoArrangement:nil];wait([]{return !fileOperationPending();});
 assert(order().count==2&&[order()[1][@"id"] isEqual:key]);
 [studio focusRow:1];assert(showingDevices()&&!findKey(panel,RelayKey::Toggle,2));
 press(samplerTab);assert(!showingDevices()&&!editorPanel.hidden);
 puts("PASS: FX menu guards stale selection, inserts duplicate effects, bypasses, reorders, removes and restores");
}

static void automationViewport(){
 // Dense document, narrow viewport. Only the visible points and edge segments
 // should be drawn as the user pans through the envelope.
 auto wave=[[ClipLane alloc]initWithFrame:NSMakeRect(0,0,Layout::lane,Layout::row)];
 auto lane=[[AutomationLane alloc]initWithFrame:wave.frame];
 lane.wave=wave;
 auto points=[NSMutableArray array];
 for(unsigned i=0;i<32768;++i)
  [points addObject:@{@"tick":@(i*120),@"value":@(i%17/16.),@"shape":@"linear"}];
 auto target=@{@"kind":@"gain"};
 [lane bind:@{@"target":target,@"min":@0,@"max":@1}
    track:@{@"id":@"test",@"automation":@[@{@"target":target,@"enabled":@YES,@"points":points}]}];
 wave.duration=7680;
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(nullptr,Layout::lane*2,Layout::row*2,8,0,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);assert(ctx);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 CGContextScaleCTM(ctx,2,2);
 double start=CACurrentMediaTime();
 for(unsigned i=0;i<100;++i){@autoreleasepool{
  wave.first=(10000+i)*120;
  assert([lane lower:wave.first]==10000+i);
  assert([lane hit:[lane position:points[10001+i]]]==10001+i);
  [lane drawRect:lane.bounds];
 }}
 printf("Automation · 32,768 points, 64 visible · %.3f ms/frame at 2x\n",(CACurrentMediaTime()-start)*10);
 [NSGraphicsContext restoreGraphicsState];CGContextRelease(ctx);
}

static void checkAutomation(){
 ruler.following=NO;
 [ruler setViewport:Timeline{3840,7680}];
 auto strip=scroll.rows[1];
 auto fader=(RelayFader*)[strip viewWithTag:2];
 auto right=[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSZeroPoint modifierFlags:0
     timestamp:0 windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
 auto reveal=[[fader menuForEvent:right] itemWithTitle:@"Show Automation"];
 assert(reveal&&[NSApp sendAction:reveal.action to:reveal.target from:reveal]);
 assert(automationMode&&automationKey.state&&fader.hidden);
 AutomationLane *lane=nil;
 for(NSView *child in strip.subviews)if([child isKindOfClass:AutomationLane.class])lane=(AutomationLane*)child;
 assert(lane&&NSEqualRects(lane.frame,strip.wave.frame));
 auto mouse=[&](NSEventType type,NSPoint pos,NSEventModifierFlags flags=0,int count=1){
  return [NSEvent mouseEventWithType:type location:[lane convertPoint:pos toView:nil] modifierFlags:flags
     timestamp:0 windowNumber:mainWindow.windowNumber context:nil eventNumber:0 clickCount:count pressure:1];
 };
 assert([[lane parseValue:@"0.125"] isEqual:@0.125]);
 assert(![lane parseValue:@"-1"]&&![lane parseValue:@"0.125abc"]);
 auto start=NSMakePoint(NSWidth(lane.bounds)*.251,28);
 auto end=NSMakePoint(NSWidth(lane.bounds)*.505,36);
 auto before=projectRevision();
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,start)];
 assert([lane point:0]&&[[lane point:0][@"tick"] unsignedIntValue]==5760);
 [lane mouseDragged:mouse(NSEventTypeLeftMouseDragged,end,NSEventModifierFlagCommand)];
 assert([projectRevision() isEqual:before]&&!lane.points.count);
 [lane mouseUp:mouse(NSEventTypeLeftMouseUp,end)];
 assert(lane.points.count==1&&[lane.points[0][@"tick"] unsignedIntValue]==7718);
 [studio undoArrangement:nil];assert(!lane.points.count);
 [studio redoArrangement:nil];assert(lane.points.count==1);
 auto apply=[&](NSString *name){
  auto menu=[lane menuForEvent:mouse(NSEventTypeRightMouseDown,[lane position:lane.points[0]])];
  auto item=[menu itemWithTitle:name];
  assert(item&&[NSApp sendAction:item.action to:item.target from:item]);
 };
 apply(@"Hold Value");
 assert([lane.points[0][@"shape"] isEqual:@"hold"]);
 apply(@"Disable Automation");
 assert(![Automation::laneFor(engine.project.tracks[1][@"automation"],@{@"kind":@"gain"})[@"enabled"] boolValue]);
 apply(@"Re-enable Automation");
 assert([Automation::laneFor(engine.project.tracks[1][@"automation"],@{@"kind":@"gain"})[@"enabled"] boolValue]);
 // A remote edit during an uncommitted gesture wins. Mouse-up must not
 // replace the incoming lane with the previous local preview.
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,start)];
 NSMutableDictionary *command=[lane.command mutableCopy];
 [command addEntriesFromDictionary:@{@"action":@"replace",@"points":@[@{@"tick":@4800,@"value":@0.4,@"shape":@"linear"}]}];
 assert(!desktopCommand(command)[@"error"]);
 [lane mouseUp:mouse(NSEventTypeLeftMouseUp,start)];
 assert(lane.points.count==1&&[lane.points[0][@"tick"] intValue]==4800);
 apply(@"Delete Point");assert(!lane.points.count);
 auto mute=findKey(strip,RelayKey::Mute,2);
 auto control=[mute.contextMenu() itemWithTitle:@"Show Automation"];
 assert(control&&[NSApp sendAction:control.action to:control.target from:control]);
 assert(![lane parseValue:@"0.125"]);
 start.y=NSHeight(lane.bounds)-6;
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,start)];
 while(start.y>6){
  --start.y;
  [lane mouseDragged:mouse(NSEventTypeLeftMouseDragged,start)];
 }
 [lane mouseUp:mouse(NSEventTypeLeftMouseUp,start)];
 assert([lane.points[0][@"value"] intValue]==1&&[lane.points[0][@"shape"] isEqual:@"hold"]);
 [lane mouseDown:mouse(NSEventTypeLeftMouseDown,[lane position:lane.points[0]],0,2)];
 assert(!lane.points.count);
 [mainWindow sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
   modifierFlags:0 timestamp:0 windowNumber:mainWindow.windowNumber context:nil
   characters:@"a" charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0]];
 assert(!automationMode&&!automationKey.state&&!fader.hidden&&!lane.superview);
 auto version=projectRevision();
 NSDictionary *shown=desktopCommand(@{@"op":@"ui",@"action":@"automation",@"mode":@"on",
   @"track":engine.project.tracks[1][@"id"],@"target":@{@"kind":@"pan"}});
 assert([shown[@"automationMode"] boolValue]&&[shown[@"tracks"][1][@"automationTarget"][@"kind"] isEqual:@"pan"]);
 desktopCommand(@{@"op":@"ui",@"action":@"automation",@"mode":@"off"});
 assert(!automationMode&&[version isEqual:projectRevision()]);
 puts("PASS: automation reveal, snap, free drag, history, shape, enable, stepped edits and A shortcut");
}

// Exercise the same controls and keyboard shortcut a user sees. Raw
// controller input enters the ordinary scheduler without using a device.
static void recordingControls(){
 engine.replaceProject([RelayProject new]);
 history.reset();clearRange();clipCue={};
 for(int i=0;i<2;++i){
  SampleData silence;
  silence.pcm.resize(9600);
  silence.waveform.build(silence.pcm);
  engine.addTrack(@"offline.wav",@"sample",&silence);
 }
 engine.addTrack(@"Return",@"return");[studio refresh];
 auto menu=audioInputMenu(engine.project.tracks[0][@"id"]);
 assert([menu itemWithTitle:@"MIDI"].state==NSControlStateValueOn);
 auto master=[menu itemWithTitle:@"Resampling"];
 assert([master.representedObject[@"source"] isEqual:@"resample"]);
 assert([master.representedObject[@"monitor"] isEqual:@"off"]);
 assert(!audioInputMenu(engine.project.tracks[2][@"id"]));
 auto first=findKey(scroll.rows[0],RelayKey::Arm);
 auto second=findKey(scroll.rows[1],RelayKey::Arm);
 assert(first&&second&&!findKey(scroll.rows[2],RelayKey::Arm));
 auto f9=[](BOOL repeat=NO){
  NSString *key=[NSString stringWithFormat:@"%C",unichar(NSF9FunctionKey)];
  [mainWindow sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
     modifierFlags:NSEventModifierFlagFunction timestamp:0 windowNumber:mainWindow.windowNumber context:nil
     characters:key charactersIgnoringModifiers:key isARepeat:repeat keyCode:101]];
 };
 auto block=[](uint32_t word=0){
  if(word)input.receive(word,0,input.sourceToken(0));
  float l[512],r[512];
  struct {UInt32 count;AudioBuffer ch[2];} out={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
  assert(!engine.mixTracks(nullptr,nullptr,512,(AudioBufferList*)&out));
 };
 assert(recordPanel.hidden&&!recordKey.state&&!overdubKey.state);
 press(overdubKey);[header syncMode];
 assert(overdubKey.state&&[recordMode isEqual:@"overdub"]);
 press(overdubKey);assert(!overdubKey.state&&[recordMode isEqual:@"replace"]);
 press(first);assert(first.state&&!second.state&&engine.selected()==0);
 press(second);assert(!first.state&&second.state&&engine.selected()==1);
 armStrip(first,NSEventModifierFlagCommand);assert(first.state&&second.state);
 press(first);assert(!first.state&&second.state);
 [studio focusRow:0];assert(!first.state&&second.state);
 requestTransport(RelayKey::Stop);block();
 f9();assert(recordKey.state&&isRecording()&&!recordPanel.hidden&&!second.enabled);
 assert(!overdubKey.enabled);
 f9(YES);[header syncMode];assert(recordKey.state&&isRecording());
 block();block(0x20903060);block(0x20803000);
 assert(recordedNotes()==1);
 press(recordKey);
 assert(!isRecording()&&!hasPendingTake()&&recordPanel.hidden&&second.enabled);
 assert(overdubKey.enabled);
 auto parts=[]()->NSArray*{return engine.project.tracks[1][@"clip"][@"placements"];};
 assert(parts().count==1&&[parts()[0][@"notes"] count]==1&&!engine.project.tracks[0][@"clip"]);
 // Even if another clip is selected, F9 starts at the cursor. A collision
 // preserves the original take and offers a retry after moving the cursor.
 requestTransport(RelayKey::Stop);block();
 desktopCommand(@{@"op":@"record-mode",@"mode":@"protect",@"revision":projectRevision()});
 NSDictionary *original=parts()[0];
 desktopCommand(@{@"op":@"seek",@"tick":@960});
 clipCue={ClipCue::Midi,engine.project.tracks[1][@"id"],original[@"id"]};
 assert(clipCue.frame()&&*clipCue.frame()==0);
 press(recordKey);block();
 assert(engine.transport.position()>512);
 block(0x20903470);block(0x20803400);f9();
 assert(!recordKey.state&&hasPendingTake()&&!recordPanel.hidden&&[parts()[0] isEqual:original]);
 auto relocate=findKey(recordPanel,RelayKey::Action,1);
 assert(relocate&&!relocate.hidden);
 requestTransport(RelayKey::Pause);block();
 desktopCommand(@{@"op":@"seek",@"tick":@(BeatClock::bar*2)});
 press(relocate);
 assert(!hasPendingTake()&&recordPanel.hidden&&parts().count==2);
 assert([parts()[1][@"startTick"] unsignedIntValue]==BeatClock::bar*2);
 [studio undoArrangement:nil];assert(parts().count==1&&[parts()[0] isEqual:original]);
 puts("PASS: exclusive and additive arm, F9, recorded MIDI, collision recovery at cursor and undo");
}

#include "create-menu.mm"
#include "edit-keys.mm"
#include "resize.mm"
#include "navigation-keys.mm"
int main(){@autoreleasepool{
 [NSApplication sharedApplication];
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 for(int i=0;i<8;++i){
  SampleData silence;
  silence.pcm.resize(96000);
  silence.waveform.build(silence.pcm);
  engine.addTrack(@"offline.wav",@"sample",&silence);
 }
 double windowStart=CACurrentMediaTime();
 [studio buildWindow];
 printf("Cold window %.3f ms\n",(CACurrentMediaTime()-windowStart)*1000);
 // First-page preparation may resolve a different size on a worker while
 // the window uses both faces. Alternate sizes to expose stale cache keys.
 dispatch_apply(8,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t i){
  @autoreleasepool{
   CGFloat size=i%2?10:19;
   bool bold=i%4>=2;
   auto font=RelayStyle::plex(size,bold);
   assert(font.pointSize==size);
   assert([font.fontName isEqual:bold?@"IBMPlexMono-SemiBold":@"IBMPlexMono-Medium"]);
  }
 });
 assert(faderPosition(true,-1)==-50&&mixerValue(true,50)==1);
 MidiIndicator *light=nil;
 for(NSView *child in header.subviews)if([child isKindOfClass:MidiIndicator.class])light=(MidiIndicator*)child;
 assert(light&&light.action==@selector(showDiagnostics:)&&light.target==studio);
 midiActivity=true;[light tick:1];
 assert(light.lit&&!midiActivity);
 [light tick:1.05];assert(light.lit);
 [light tick:1.12];assert(!light.lit);
 assert(![activity isDescendantOf:mainWindow.contentView]);
 puts("PASS: MIDI activity flashes, holds and clears without a footer");
 checkWindowLayout();
 checkRulerSeek();checkRegionRateCue();checkRegionGestures();checkMidiGestures();checkEditKeys();checkNavigationKeys();
 presentationControls();presentationMotion();
 auto file=projectMenu(studio);
 assert(![file itemWithTitle:@"Insert Audio Track"]);
 auto save=[file itemWithTitle:@"Save"],saveAs=[file itemWithTitle:@"Save As…"];
 assert(save.action==@selector(save:)&&saveAs.action==@selector(saveAs:));
 assert([save.keyEquivalent isEqual:@"s"]&&[saveAs.keyEquivalent isEqual:@"s"]);
 assert(save.keyEquivalentModifierMask==NSEventModifierFlagCommand);
 assert(saveAs.keyEquivalentModifierMask==(NSEventModifierFlagCommand|NSEventModifierFlagShift));
 for(NSMenuItem *item in file.itemArray)if(!item.isSeparatorItem){
  assert(item.target==studio&&[studio respondsToSelector:item.action]);
  for(NSView *v in mainWindow.contentView.subviews)
   if([v isKindOfClass:NSButton.class])assert(((NSButton*)v).action!=item.action);
 }
 auto checkImportKeys=[&](bool enabled){
  updateDeviceControls();
  [file update];
  assert([file itemWithTitle:@"New"].enabled==enabled&&[file itemWithTitle:@"Open…"].enabled==enabled);
  assert(sampleButton.enabled==enabled&&save.enabled==!agentSaving&&saveAs.enabled==!agentSaving);
 };
 agentSaving=true;checkImportKeys(false);agentSaving=false;
 startingDevices=true;checkImportKeys(false);
 startingDevices=false;checkImportKeys(true);
 fileChooser=[NSTask new];checkImportKeys(false);
 [studio newProject:nil];
 assert(!loadingSamples);
 fileChooser=nil;checkImportKeys(true);
 loadingSamples=true;checkImportKeys(false);
 [studio openProject:nil];[studio addSample:nil];
 assert(!fileChooser);
 loadingSamples=false;checkImportKeys(true);
 puts("PASS: startup, picker and import exclude overlapping file actions");
 assert(needsSavePrompt());
 currentPath=@"test.relayproject";savedSelection=engine.project.selected;
 assert(!needsSavePrompt());
 savedSelection=@"other";assert(needsSavePrompt());
 savedSelection=engine.project.selected;dirty=YES;assert(needsSavePrompt());
 dirty=NO;currentPath=nil;savedSelection=nil;
 puts("PASS: skip prompts only for unchanged sampler projects with saved selection");
 // Feed a display position distinct from the stopped engine clock.
 auto cursorX=[](NSView *parent)->double{
  for(NSView *child in parent.subviews)
   if([child isKindOfClass:Playhead.class]&&!child.hidden)return child.frame.origin.x;
  return -1;
 };
 engine.current()->playing=true;
 [studio presentFrame:24000 atTime:1];
 assert(cursorX(mainWindow.contentView)==Layout::sidebar+Layout::lane/32.);
 assert(cursorX(editorPanel)==16+[editorPanel span]/2);
 presentEditor(true);
 [studio presentFrame:24000 atTime:1.01];
 assert(cursorX(roll)==Roll::x+Roll::w/4);
 [studio presentFrame:0 atTime:1.02];
 assert(cursorX(roll)==Roll::x&&cursorX(mainWindow.contentView)==Layout::sidebar);
 engine.current()->playing=false;
 presentEditor(false);
 puts("PASS: single presentation frame aligns arrangement, sampler and roll cursors");
 auto rows=scroll.documentView;
 auto play=findKey(mainWindow.contentView,RelayKey::Play);
 auto pause=findKey(mainWindow.contentView,RelayKey::Pause);
 auto stop=findKey(mainWindow.contentView,RelayKey::Stop);
 auto expect=[&](RelayButton *selected){
  assert(play.state+pause.state+stop.state==1&&selected.state);
 };
 expect(stop);
 space();expect(play);
 bool startingDark=RelayStyle::dark();
 auto originalRevision=documentRevision;
 [studio toggleTheme:nil];expect(play);
 assert(startingDark!=RelayStyle::dark()&&originalRevision==documentRevision);
 [studio toggleTheme:nil];expect(play);
 space(YES);expect(play);
 engine.transport.advance(512);
 space();expect(pause);
 engine.transport.advance(512);assert(engine.transport.position()==512);
 space();expect(play);
 [stop performClick:nil];expect(stop);
 auto text=[[NSTextView alloc]initWithFrame:NSMakeRect(0,0,100,20)];
 [mainWindow.contentView addSubview:text];
 assert([mainWindow makeFirstResponder:text]);
 space();expect(stop);assert([text.string isEqual:@" "]);
 [mainWindow makeFirstResponder:nil];[text removeFromSuperview];
 space(NO,NSEventModifierFlagShift);expect(stop);
 puts("PASS: Space toggles playback once per press and respects text input and modifiers");
 [pause performClick:nil];expect(stop);
 [play performClick:nil];expect(play);
 [play performClick:nil];expect(play);
 engine.transport.advance(512);
 [stop performClick:nil];expect(stop);
 // Force the race window: audio has not yet observed the rewind.
 [header syncMode];expect(stop);
 NSDictionary *status=desktopCommand(@{@"op":@"status"});
 assert([status[@"transportMode"] isEqual:@"stopped"]&&[status[@"transportFrame"] intValue]==0);
 desktopCommand(@{@"op":@"play"});expect(play);
 assert(engine.transport.advance(512).rewind);
 desktopCommand(@{@"op":@"pause"});expect(pause);
 desktopCommand(@{@"op":@"tempo",@"bpm":@130});expect(stop);
 desktopCommand(@{@"op":@"play"});expect(play);
 desktopCommand(@{@"op":@"stop"});expect(stop);
 engine.transport.advance(512);expect(stop);
 puts("PASS: one transport key selected across AppKit, controller and pending rewinds");
 [scroll.contentView scrollToPoint:NSMakePoint(0,52)];
 auto before=scroll.documentVisibleRect;
 assert(before.origin.y>0);
 auto attack=findKey(editorPanel,RelayKey::Mode,2);
 press(attack);
 using Clock=std::chrono::steady_clock;
 std::vector<double> times;
 for(int i=0;i<500;i++){@autoreleasepool{
  auto start=Clock::now();
  press(play);
  assert(engine.transport.running()&&play.state&&!pause.state);
  engine.transport.advance(512);
  press(pause);
  assert(!engine.transport.running()&&pause.state&&!play.state);
  engine.transport.advance(512);
  times.push_back(std::chrono::duration<double,std::micro>(Clock::now()-start).count());
  assert(rows==scroll.documentView&&NSEqualRects(before,scroll.documentVisibleRect)&&attack.state);
 }}
 press(stop);engine.transport.advance(512);assert(!engine.transport.position());
 auto loop=findKey(rows,RelayKey::Action,1);
 press(loop);expect(play);assert(engine.voices[1]->playing&&[loop.title isEqual:@"Source on"]);
 press(loop);assert(!engine.voices[1]->playing);
 press(findKey(rows,RelayKey::Mute,2));assert(engine.voices[1]->mix.mute);
 press(findKey(rows,RelayKey::Solo,3));assert(engine.voices[1]->mix.solo);
 for(unsigned i=0;i<64;i++){
  press(findKey(rows,RelayKey::Track,i%8));
  assert(engine.selected()==i%8&&rows==scroll.documentView);
 }
 std::sort(times.begin(),times.end());
 printf("PASS: 500 play/pause pairs, stable scroll and zoom, loop, mute, solo and 64 track selections. Handler pair p95 %.1f us\n",times[474]);
 // Programmatic edits should update the existing strip without disrupting focus.
 auto strip=scroll.rows[1];
 auto selected=engine.selected();
 auto viewport=scroll.documentVisibleRect;
 auto beforeTrackEdits=engine.project.document;
 editTrack(@{@"op":@"track-mix",@"gain":@0.5,@"pan":@-0.25,@"mute":@NO,@"solo":@NO,@"loop":@YES},1);
 assert([loop.title isEqual:@"Source on"]);
 assert(!findKey(strip,RelayKey::Mute,2).state&&!findKey(strip,RelayKey::Solo,3).state);
 assert([[(RelayFader*)[strip viewWithTag:2] readout] isEqual:mixReadout(false,0.5)]);
 assert([[(RelayFader*)[strip viewWithTag:3] readout] isEqual:mixReadout(true,-0.25)]);
 editTrack(@{@"op":@"track-rename",@"name":@"Test"},1);
 assert([findKey(strip,RelayKey::Track,1).title isEqual:@"Test"]);
 editTrack(@{@"op":@"sampler-set",@"divisions":@4},1);
 assert([history.undo.lastObject.kind isEqual:@"sampler"]);
 auto afterTrackEdits=engine.project.document;
 for(int i=0;i<3;++i)[studio undoArrangement:nil];
 assert([engine.project.document isEqual:beforeTrackEdits]);
 assert(findKey(strip,RelayKey::Mute,2).state&&findKey(strip,RelayKey::Solo,3).state);
 for(int i=0;i<3;++i)[studio redoArrangement:nil];
 assert([engine.project.document isEqual:afterTrackEdits]);
 assert([loop.title isEqual:@"Source on"]&&[findKey(strip,RelayKey::Track,1).title isEqual:@"Test"]);
 assert(scroll.rows[1]==strip&&engine.selected()==selected&&NSEqualRects(viewport,scroll.documentVisibleRect));
 puts("PASS: remote mixer, rename and sampler edits preserve scroll, focus and strip identity");
 scrollPlayback();
 NSString *mixID=engine.project.tracks[1][@"id"];
 NSDictionary *mix=desktopCommand(@{@"op":@"track-mix",@"track":mixID,@"revision":projectRevision(),
                                     @"gain":@0.1,@"pan":@0.5,@"duration":@500});
 assert(!mix[@"error"]&&motions.size()==1);
 auto fader=(RelayFader*)[scroll.rows[1] viewWithTag:2];
 assert(fader&&fader.visualOffset!=0&&std::abs(fader.doubleValue+20)<.001);
 auto actual=engine.voices[1]->mix.gain.load();
 assert(std::abs(actual-.1)<.001);
 advanceMotions(motions[0].start+.25,0);
 assert(fader.visualOffset!=0&&engine.voices[1]->mix.gain.load()==actual);
 desktopCommand(@{@"op":@"ui",@"action":@"cancel"});
 assert(!fader.visualOffset&&motions.empty()&&engine.voices[1]->mix.gain.load()==actual);
 puts("PASS: knob interpolation never changes audio gain or control values");
 automationViewport();checkAutomation();
 engine.removeTrack(0);
 [studio refresh];
 assert(scroll.rows.count==7);
 for(unsigned i=0;i<7;i++){
  TrackStrip *strip=scroll.rows[i];
  assert(strip.meter.index==i&&strip.wave.index==i);
  assert(strip.superview==scroll.documentView);
 }
 engine.replaceProject([RelayProject new]);
 [studio refresh];
 assert(!scroll.rows.count);
 [studio presentFrame:0 atTime:5];
 puts("PASS: row controls follow removal and empty project replacement");
 checkCreationMenus();
 projectRefresh(4);projectRefresh(32);
 assert(![studio validateMenuItem:[createMenu() itemWithTitle:@"Insert Audio Track"]]);
 deviceControls();
 recordingControls();
 engine.shutdown();
}}
