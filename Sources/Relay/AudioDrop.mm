// One Finder file maps to one placement. A drop beneath the last strip
// adds the audio track and clip in a single history action.
struct AudioDrop {
 NSString *track;
 unsigned frame;
 NSRect marker;
 NSDictionary *request(NSString *path)const{
  if(track)return @{@"op":@"regions-place",@"track":track,@"path":path,@"startFrame":@(frame)};
  return @{@"op":@"regions-place-new",@"path":path,@"startFrame":@(frame)};
 }
};

static std::optional<AudioDrop> audioDropAt(NSPoint p,NSEventModifierFlags flags){
 using namespace Layout;
 if(recording||!canStartImport()||fileOperationPending()||mainWindow.attachedSheet||
    p.x<sidebar||p.x>=sidebar+ruler.laneWidth||p.y<0)return {};
 auto index=unsigned(p.y/row);
 Timeline view{ruler.first,ruler.duration};
 BeatClock clock{engine.project.arrangement?[engine.project.arrangement[@"sampleRate"] doubleValue]:rate,
                 double(engine.project.bpm)};
 double tick=view.first+(p.x-sidebar)/ruler.laneWidth*view.duration;
 if(unsigned grid=snapGrid(flags))tick=round(tick/grid)*grid;
 auto frame=std::llround(tick*clock.framesPerTick());
 if(frame<0||frame>=clock.rate*MediaLimits::arrangementSeconds)return {};
 CGFloat x=sidebar+view.fraction(tick)*ruler.laneWidth;
 NSRect marker=NSMakeRect(std::clamp(x,CGFloat(sidebar),sidebar+ruler.laneWidth-2),index*row,2,row);
 if(index>=engine.voices.size()){
  if(engine.voices.size()>=32)return {};
  return AudioDrop{nil,unsigned(frame),marker};
 }
 auto &voice=*engine.voices[index];
 if(!voice.audioLane&&!voice.regions.active)return {};
 if(hasMidi(engine.project.tracks[index][@"clip"]))marker.size.height=row/2.;
 if(p.y>=NSMaxY(marker))return {};
 auto deviceFrame=regionFrame(frame,clock.rate,rate);
 auto it=voice.regions.firstAfter(deviceFrame);
 if(it!=voice.regions.spans.end()&&it->start<=deviceFrame)return {};
 return AudioDrop{engine.project.tracks[index][@"id"],unsigned(frame),marker};
}

@interface ArrangementSurface:Canvas <NSDraggingDestination>{
 NSString *audioPath;
 uint64_t dropRevision;
 Playhead *dropMarker;
}
@end
@implementation ArrangementSurface
-(instancetype)initWithFrame:(NSRect)frame{
 if((self=[super initWithFrame:frame]))[self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
 return self;
}
-(NSMenu*)menuForEvent:(NSEvent*)event{return createMenu();}
-(NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender{
 dropMarker.hidden=YES;audioPath=nil;
 NSPasteboard *board=sender.draggingPasteboard;
 if(!(sender.draggingSourceOperationMask&NSDragOperationCopy)||board.pasteboardItems.count!=1)return NSDragOperationNone;
 NSDictionary *options=@{NSPasteboardURLReadingFileURLsOnlyKey:@YES,
                         NSPasteboardURLReadingContentsConformToTypesKey:@[UTTypeAudio.identifier]};
 NSArray<NSURL*> *files=[board readObjectsForClasses:@[NSURL.class] options:options];
 audioPath=files.firstObject.path;
 dropRevision=documentRevision;
 return [self draggingUpdated:sender];
}
-(std::optional<AudioDrop>)destination:(id<NSDraggingInfo>)sender{
 if(!audioPath||dropRevision!=documentRevision||scroll.documentView!=self)return {};
 NSPoint p=[self convertPoint:sender.draggingLocation fromView:nil];
 if(!NSPointInRect(p,self.visibleRect))return {};
 return audioDropAt(p,NSEvent.modifierFlags);
}
-(NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender{
 auto target=[self destination:sender];
 if(!target){dropMarker.hidden=YES;return NSDragOperationNone;}
 if(!dropMarker)dropMarker=playhead(self,0,Layout::row,RelayStyle::Accent);
 dropMarker.frame=target->marker;dropMarker.hidden=NO;
 return NSDragOperationCopy;
}
-(void)draggingExited:(id<NSDraggingInfo>)sender{dropMarker.hidden=YES;audioPath=nil;}
-(void)draggingEnded:(id<NSDraggingInfo>)sender{[self draggingExited:sender];}
-(BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender{return [self destination:sender].has_value();}
-(BOOL)performDragOperation:(id<NSDraggingInfo>)sender{
 auto target=[self destination:sender];
 NSString *path=audioPath;
 [self draggingExited:sender];
 if(!target)return NO;
 @try{
  placeRegion(target->request(path),^(NSException *error){if(error)showIssue(error.reason);});
  return YES;
 }@catch(NSException *error){showIssue(error.reason);return NO;}
}
@end
