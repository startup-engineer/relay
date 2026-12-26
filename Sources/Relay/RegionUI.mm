// Geometry follows the same device-frame boundaries as the waveform tiles.
// Edits convert back to the document clock only at the interaction boundary.
static bool submitRegionEdit(NSDictionary *edit,uint64_t revision){
 @try{
  checkRevision(revision);
  NSMutableDictionary *q=[@{@"op":@"regions-edit",@"edits":@[edit]} mutableCopy];
  editRegions(q);
  if([edit[@"action"] isEqual:@"duplicate"]&&edit[@"id"]){
   selectRegion(@{@"track":edit[@"track"],@"region":edit[@"id"]});
   focusEdit(EditFocus::Audio,trackIndex(edit),edit[@"id"]);
  }
  return true;
 }@catch(NSException *e){showIssue(e.reason);NSBeep();return false;}
}
static NSDictionary *duplicateRegion(NSDictionary *r,NSDictionary *row){
 uint64_t length=[r[@"lengthFrames"] unsignedIntValue];
 uint64_t next=[r[@"startFrame"] unsignedIntValue]+length;
 for(NSDictionary *other in row[@"regions"]){
  uint64_t start=[other[@"startFrame"] unsignedIntValue];
  if(start>=next+length)break;
  next=std::max<uint64_t>(next,start+[other[@"lengthFrames"] unsignedIntValue]);
 }
 if(next+length>frameLimit(engine.project.arrangement))return nil;
 return @{@"action":@"duplicate",@"track":row[@"id"],@"region":r[@"id"],
          @"startFrame":@(next),@"id":NSUUID.UUID.UUIDString};
}
static double laneHeight(unsigned i){
 return hasMidi(engine.project.tracks[i][@"clip"])?Layout::row/2.:Layout::row;
}
#include "WarpUI.mm"
@implementation ClipLane (RegionEditing)
-(double)framesPerPoint{
 return BeatClock{rate,double(engine.transport.bpm())}.framesPerTick()*_duration/NSWidth(self.bounds);
}
-(NSDictionary*)hitRegion:(NSPoint)p frame:(unsigned*)frame edge:(int*)edge{
 auto &plan=engine.voices[_index]->regions;
 if(!plan.active||p.y>=laneHeight(_index))return nil;
 double scale=[self framesPerPoint];
 double absolute=(p.x+_first*NSWidth(self.bounds)/_duration)*scale;
 double at=std::max(0.,absolute);
 *frame=regionFrame(lround(at),rate,[engine.project.arrangement[@"sampleRate"] doubleValue]);
 auto it=plan.firstAfter(at);
 if(it==plan.spans.end()||at<it->start)return nil;
 double handle=std::min(6*scale,(it->end-it->start)*.22);
 *edge=at-it->start<handle?-1:it->end-at<handle?1:0;
 return engine.project.tracks[_index][@"regions"][it-plan.spans.begin()];
}
-(BOOL)beginRegion:(NSEvent*)event{
 pendingEdit=nil;dragSource=nil;warpHandle=0;warpPreview=nil;copyDrag=NO;
 NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
 if(!engine.voices[_index]->regions.active||p.y>=laneHeight(_index)){selectRegion(nil);return NO;}
 unsigned frame=0;

 NSDictionary *r=[self hitRegion:p frame:&frame edge:&dragEdge];
 NSString *track=engine.project.tracks[_index][@"id"];
 selectRegion(r?@{@"track":track,@"region":r[@"id"]}:nil);
 if(r)focusEdit(EditFocus::Audio,_index,r[@"id"]);
 if(!r)return YES;
 if(!r[@"repeatFrames"]&&r[@"warp"]&&p.y>=laneHeight(_index)-10){
  WarpUI::Geometry map(r);
  double at=double(frame)-[r[@"startFrame"] doubleValue];
  double tolerance=5*[self framesPerPoint]*[engine.project.arrangement[@"sampleRate"] doubleValue]/rate;
  auto index=map.hit(at,tolerance);
  if(event.clickCount==2){
   NSArray *markers=map.toggle(at,index);
   if(markers)WarpUI::submit(WarpUI::command(track,r,@{@"markers":markers}),documentRevision);
   return YES;
  }
  warpHandle=index;
 }
 if(event.clickCount==2){
  unsigned at=snapFrame(frame,snapGrid(event.modifierFlags),engine.project.arrangement,engine.project.bpm);
  submitRegionEdit(@{@"action":@"split",@"track":track,@"region":r[@"id"],@"atFrame":@(at)},documentRevision);
 }else{
  dragRevision=documentRevision;dragSource=r;downX=p.x;dragToken=selectionToken;dragTrack=nil;
 }
 return YES;
}
-(void)dragRegion:(NSEvent*)event{
 if(documentRevision!=dragRevision||![dragSource[@"id"] isEqual:regionSelection[@"region"]]||
    ![regionSelection[@"track"] isEqual:engine.project.tracks[_index][@"id"]]){
  transferPreview.hidden=YES;dragSource=nil;pendingEdit=nil;warpHandle=0;warpPreview=nil;self.needsDisplay=YES;showIssue(@"Selection changed. Drag again.");return;
 }
 auto pointer=[self convertPoint:event.locationInWindow fromView:nil];
 double dx=pointer.x-downX;
 if(!pendingEdit&&!warpPreview&&fabs(dx)<2&&(dragEdge||warpHandle||(pointer.y>=0&&pointer.y<Layout::row)))return;
 ruler.following=NO;
 auto header=engine.project.arrangement;
 double hz=[header[@"sampleRate"] doubleValue],limit=frameLimit(header);
 if(warpHandle){
  WarpUI::Geometry map(dragSource);
  double tick=map.tick(warpHandle)+dx*[self framesPerPoint]*hz/rate/map.framesPerTick;
  if(unsigned grid=snapGrid(event.modifierFlags))tick=std::round(tick/grid)*grid;
  double lo=std::max(map.tick(warpHandle-1)+1,ceil(map.offset/map.framesPerTick));
  double hi=std::min(map.tick(warpHandle+1)-1,floor((map.offset+[dragSource[@"lengthFrames"] doubleValue]-1)/map.framesPerTick));
  if(hi>=lo)warpPreview=@(std::llround(std::clamp(tick,lo,hi)));
  self.needsDisplay=YES;return;
 }
 double start=[dragSource[@"startFrame"] doubleValue],length=[dragSource[@"lengthFrames"] doubleValue];
 double end=start+length;
 double raw=(dragEdge>0?end:start)+dx*[self framesPerPoint]*hz/rate;
 unsigned grid=snapGrid(event.modifierFlags);
 auto value=snapFrame(lround(std::clamp(raw,0.,limit)),grid,header,engine.project.bpm);
 if(!dragEdge){
  if(fabs(dx)<2)value=unsigned(start);
  double scale=NSWidth(self.bounds)/(_duration*ArrangementEdit::clock().framesPerTick());
  [self previewTransfer:event x:(value-_first*ArrangementEdit::clock().framesPerTick())*scale width:length*scale];
 }
 copyDrag=!dragEdge&&(event.modifierFlags&NSEventModifierFlagOption);
 previewStart=dragEdge>0?start:value;
 previewEnd=dragEdge<0?end:dragEdge>0?value:value+length;
 pendingEdit=@{@"track":regionSelection[@"track"],@"region":dragSource[@"id"],
   @"action":dragEdge?@"trim":@"move",(dragEdge>0?@"endFrame":@"startFrame"):@(value)};
 self.needsDisplay=YES;
}
-(void)finishRegion{
 if(warpPreview&&warpHandle){
  NSMutableArray *markers=[dragSource[@"warp"][@"markers"] mutableCopy];
  NSMutableDictionary *marker=[markers[warpHandle] mutableCopy];
  if(![marker[@"tick"] isEqual:warpPreview]&&[regionSelection[@"region"] isEqual:dragSource[@"id"]]&&
     _index<engine.project.tracks.count&&[regionSelection[@"track"] isEqual:engine.project.tracks[_index][@"id"]]){
   marker[@"tick"]=warpPreview;markers[warpHandle]=marker;
   WarpUI::submit(WarpUI::command(regionSelection[@"track"],dragSource,@{@"markers":markers}),dragRevision);
  }
 }
 warpHandle=0;warpPreview=nil;
 transferPreview.hidden=YES;
 if(dragToken!=selectionToken)pendingEdit=nil;
 if(pendingEdit&&!dragEdge&&(copyDrag||![dragTrack isEqual:pendingEdit[@"track"]])){
  @try{if(dragTrack)transferClip(dragTrack,previewStart,true,copyDrag,dragRevision);}
  @catch(NSException *e){showIssue(e.reason);}
 }else if(pendingEdit)submitRegionEdit(pendingEdit,dragRevision);
 dragSource=nil;pendingEdit=nil;self.needsDisplay=YES;
}
-(void)drawRegionSelection{
 if(!regionSelection)return;
 NSDictionary *t=engine.project.tracks[_index];
 if(![regionSelection[@"track"] isEqual:t[@"id"]])return;
 NSUInteger i=[[t[@"regions"] valueForKey:@"id"] indexOfObject:regionSelection[@"region"]];
 auto &plan=engine.voices[_index]->regions;
 if(i>=plan.spans.size())return;
 auto span=plan.spans[i];
 NSString *override=t[@"regions"][i][@"color"];
 unsigned outline=TrackColors::foreground(override?TrackColors::rgb(override):TrackColors::base(t));
 double hz=[engine.project.arrangement[@"sampleRate"] doubleValue];
 bool preview=pendingEdit&&dragRevision==documentRevision;
 if(preview){span.start=regionFrame(previewStart,hz,rate);span.end=regionFrame(previewEnd,hz,rate);}
 if(span.start>=span.end)return;
 Timeline page{_first,_duration};
 double scale=[self framesPerPoint];
 double x=page.fraction(0)*NSWidth(self.bounds)+span.start/scale;
 NSRect box=NSMakeRect(x,0,(span.end-span.start)/scale,laneHeight(_index));
 if(preview){
  [[ink(0xbc4815) colorWithAlphaComponent:.15]setFill];
  NSRectFillUsingOperation(box,NSCompositingOperationSourceOver);
 }
 if(!preview&&!t[@"regions"][i][@"repeatFrames"])WarpUI::draw(t[@"regions"][i],box,scale*hz/rate,warpHandle,warpPreview);
 [ink(preview?RelayStyle::Accent:outline)setFill];
 NSFrameRectWithWidth(box,.8);
 for(double edge:{x,NSMaxX(box)-1})NSRectFill(NSMakeRect(edge,NSMidY(box)-4,1,8));
}
-(NSMenu*)regionMenu:(NSEvent*)event{
 if(_index>=engine.voices.size())return nil;
 auto t=engine.project.tracks[_index];NSString *track=t[@"id"];
 auto header=engine.project.arrangement;

 auto point=[self convertPoint:event.locationInWindow fromView:nil];
 if(!engine.voices[_index]->sampler||(t[@"regions"]&&point.y>=laneHeight(_index))){
  NSMenu *menu=colorMenu(track,nil,true);
  [self addMidiActions:menu at:point];return menu;
 }
 bool lane=engine.voices[_index]->audioLane;
 if(!header)header=linearArrangement(lround(rate));
 unsigned at=0;int edge=0;
 auto r=[self hitRegion:point frame:&at edge:&edge];
 if(!t[@"regions"]){
  double frame=(point.x+_first*NSWidth(self.bounds)/_duration)*[self framesPerPoint];
  at=regionFrame(lround(std::max(0.,frame)),rate,[header[@"sampleRate"] doubleValue]);
 }
 unsigned rawFrame=at;
 at=snapFrame(at,snapGrid(event.modifierFlags),header,engine.project.bpm);
 selectRegion(r?@{@"track":track,@"region":r[@"id"]}:nil);
 if(r)focusEdit(EditFocus::Audio,_index,r[@"id"]);
 NSMenu *menu=colorMenu(track,r[@"id"],!r&&!t[@"regions"]);
 [menu addItem:NSMenuItem.separatorItem];
 auto item=[&](NSString *title,NSDictionary *edit){
  auto action=[menu addItemWithTitle:title action:@selector(regionAction:) keyEquivalent:@""];
  action.target=self;action.representedObject=@{@"revision":@(documentRevision),@"edit":edit};
 };
 if(r){
  item(@"Loop Clip",@{@"action":@"repeat",@"track":track,@"region":r[@"id"],@"enabled":@(!r[@"repeatFrames"])});
  [menu itemWithTitle:@"Loop Clip"].state=r[@"repeatFrames"]?NSControlStateValueOn:NSControlStateValueOff;
  if(!r[@"repeatFrames"])[self addWarpActions:menu track:track row:r frame:rawFrame tolerance:5*[self framesPerPoint]*[header[@"sampleRate"] doubleValue]/rate];
  item(@"Split Here",@{@"action":@"split",@"track":track,@"region":r[@"id"],@"atFrame":@(at)});
  if(auto copy=duplicateRegion(r,t))item(@"Duplicate into Next Gap",copy);
  item(@"Delete Region",@{@"action":@"delete",@"track":track,@"region":r[@"id"]});
 }else{
  unsigned length=regionFrame(engine.voices[_index]->length(),rate,header?[header[@"sampleRate"] doubleValue]:rate);
  unsigned end=frameLimit(header);
  for(NSDictionary *other in t[@"regions"]){
   unsigned start=[other[@"startFrame"] unsignedIntValue];
   if(start>=at){end=start;break;}
  }
  if(end>at)item(t[@"regions"]?@"Place Audio File Here…":@"Create Region from Audio File…",
                  @{@"action":@"file",@"track":track,@"startFrame":@(at)});
  if(!lane&&end>at)item(t[@"regions"]?@"Place Source Here":@"Convert to Audio Region",
       @{@"action":@"add",@"name":t[@"name"],@"track":track,@"startFrame":@(at),@"lengthFrames":@(std::min(length,end-at))});
 }
 if(t[@"regions"]){
  [menu addItem:NSMenuItem.separatorItem];
  item(lane?@"Clear Audio Regions":@"Clear Regions and Return to Sampler",@{@"action":@"detach",@"track":track});
 }
 if(!lane)[self addMidiActions:menu at:point];
 return menu;
}
-(void)regionAction:(NSMenuItem*)sender{
 NSDictionary *q=sender.representedObject;
 NSDictionary *edit=q[@"edit"];
 if([edit[@"action"] isEqual:@"file"]){
  chooseFile(@"sample",^(NSString *path){
   @try{
    checkRevision([q[@"revision"] unsignedLongLongValue]);
    placeRegion(@{@"track":edit[@"track"],@"path":path,@"startFrame":edit[@"startFrame"]},nil);
   }@catch(NSException *e){showIssue(e.reason);}
  });
  return;
 }
 submitRegionEdit(edit,[q[@"revision"] unsignedLongLongValue]);
}
@end
