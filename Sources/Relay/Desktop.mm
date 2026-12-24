#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Engine.h"
#include <sys/file.h>
#include <sys/stat.h>

static NSColor *ink(unsigned rgb){
 return [NSColor colorWithSRGBRed:(rgb>>16)/255. green:((rgb>>8)&255)/255. blue:(rgb&255)/255. alpha:1];
}
@interface Canvas:NSView
@end
@implementation Canvas
-(BOOL)isFlipped{return YES;}
@end
static Canvas *panel(NSView *parent,NSRect frame,unsigned color){
 Canvas *v=[[Canvas alloc]initWithFrame:frame];v.wantsLayer=YES;
 v.layer.backgroundColor=ink(color).CGColor;v.layer.cornerRadius=9;[parent addSubview:v];return v;
}
static NSTextField *label(NSView *v,NSString *text,NSRect r,int size,unsigned color){
 NSTextField *l=[NSTextField labelWithString:text];l.frame=r;
 l.font=[NSFont systemFontOfSize:size weight:size>=15?NSFontWeightSemibold:NSFontWeightMedium];
 l.textColor=ink(color);l.lineBreakMode=NSLineBreakByTruncatingMiddle;[v addSubview:l];return l;
}
static constexpr unsigned mint=0xe1e1d5,white=0xf7f6ee,dim=0xbcbcb1,bg=0x1c1d1a;
static NSTextField *activity,*master,*titleLabel;
static NSWindow *mainWindow;
static NSPopUpButton *picker;
// Non-overlay scroll bars can reduce the viewport by a few points.
// Always pin the channel strips to the ruler, including during momentum.
@interface TrackViewport:NSClipView
@end
@implementation TrackViewport
-(NSRect)constrainBoundsRect:(NSRect)proposed{
 NSRect result=[super constrainBoundsRect:proposed];
 result.origin.x=0;
 return result;
}
@end
@interface TrackList:NSScrollView
@end
@implementation TrackList
-(void)scrollWheel:(NSEvent*)event{
 // Do not start a momentum gesture when the timeline is already fully visible.
 if(NSHeight(self.documentView.frame)<=NSHeight(self.contentView.bounds))return;
 [super scrollWheel:event];
}
@end
static TrackList *scroll;
static NSString *currentPath,*savedSelection;
static BOOL dirty;
static uint64_t documentRevision;
static void changed(NSString *message){
 ++documentRevision;dirty=YES;mainWindow.documentEdited=YES;activity.stringValue=message;
}
static void alert(NSString *message){
 NSAlert *a=[NSAlert new];a.messageText=@"Relay";a.informativeText=message;[a runModal];
}
static void updateLabel(NSTextField *field,NSString *text){
 if(![field.stringValue isEqualToString:text])field.stringValue=text;
}
static double mediaReadMs,mediaDecodeMs,mediaPageMs,mediaInstallMs,mediaRefreshMs;
static double windowMs,deviceMs,discoveryMs,startOutputMs;
static bool startingDevices=false;
static double launchTime,refreshTime,firstDisplayMs;
static NSString *lastLoadEvent=@"launch";
static double lastLoadTime;
static void markLoad(NSString *event){
 lastLoadEvent=event;
 lastLoadTime=CACurrentMediaTime();
}
static NSButton *instrumentButton,*sampleButton,*openButton,*newButton;
static void updateDeviceControls(){
 newButton.enabled=openButton.enabled=sampleButton.enabled=!startingDevices;
 instrumentButton.enabled=picker.enabled=!startingDevices&&picker.numberOfItems>0;
}
#include "SampleLoader.mm"
#include "FileChooser.mm"
#include "StereoPath.mm"
#include "Hardware.mm"
#include "Monitor.mm"
#include "Playhead.mm"
#include "Arrangement.mm"
#include "SliceEditor.mm"
#include "PianoRoll.mm"
@interface Studio:NSObject<NSApplicationDelegate,NSWindowDelegate>
-(void)refresh;
-(void)focusRow:(NSInteger)index;
-(BOOL)saveAs:(id)sender;
-(BOOL)save:(id)sender;
@end
static Studio *studio;
static void stopNotes(){
 input.panic=true;
 for(auto &v:engine.voices)if(v&&v->sampler)v->sampler->stop();
 activity.stringValue=@"Panic   /   Released MIDI notes and sustain";
}
#include "SequenceControl.mm"
static id desktopCommand(NSDictionary *q){
 NSString *op=q[@"op"];
 auto track=engine.current();
 auto au=track?&track->instrument:nullptr;
 if([op isEqual:@"clip"]||[op isEqual:@"clip-set"]||[op isEqual:@"clip-double"])return clipCommand(q);
 if([op isEqual:@"tempo"]){
  require(integerIn(q[@"bpm"],30,300),@"Use an integer tempo from 30 to 300");
  changeTempo([q[@"bpm"] unsignedIntValue]);changed(@"Agent   /   Tempo updated");[roll bind];
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"play"]||[op isEqual:@"pause"]||[op isEqual:@"stop"]){
  requestTransport([op isEqual:@"play"]?RelayKey::Play:[op isEqual:@"pause"]?RelayKey::Pause:RelayKey::Stop);
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"panic"]){stopNotes();return @{@"ok":@YES};}
 if([op isEqual:@"status"]||[op isEqual:@"tracks"]){
  NSMutableArray *rows=[NSMutableArray array];
  for(NSDictionary *t in engine.project.tracks)[rows addObject:[t dictionaryWithValuesForKeys:@[@"id",@"kind",@"source",@"name",@"mute",@"solo",@"gain",@"pan"]]];
  auto box=input.selected.load()?&engine.current()->port:nullptr;
  NSDictionary *sampler=@{};
  if(track&&track->sampler){
   auto &s=*track->sampler;
   sampler=@{@"choke":@(s.choke.load()),@"activeVoices":@(s.activeVoices.load()),@"firstKey":@(track->slices.root),@"slices":@(track->slices.count),@"lastKey":@(s.lastKey.load()),
    @"lastSlice":@(s.lastSlice.load()+1),@"triggers":@(s.triggerCount.load()),@"activeMask":@(s.activeMask.load())};
  }
  auto frame=engine.transport.position();
  auto p=BeatClock{rate,double(engine.transport.bpm())}.position(frame);
  auto mode=engine.transport.mode();
  NSString *state=mode==Transport::Mode::Playing?@"playing":mode==Transport::Mode::Paused?@"paused":@"stopped";
  NSDictionary *render=@{@"loadPercent":@(renderStats.loadPermille.load()/10.),
   @"peakPercent":@(renderStats.peakPermille.load()/10.),@"bufferFrames":@(renderStats.blockSize.load()),
   @"overruns":@(renderStats.overruns.load()),@"errors":@(renderStats.failures.load())};
  NSDictionary *timings=@{@"window":@(windowMs),@"devicesWorker":@(deviceMs),@"startOutputWorker":@(startOutputMs),@"refreshToDisplay":@(firstDisplayMs),@"instrumentScanWorker":@(discoveryMs),
   @"documentWorker":@(mediaReadMs),
   @"firstPagesWorker":@(mediaPageMs),@"decodeWorker":@(mediaDecodeMs),@"install":@(mediaInstallMs),@"refresh":@(mediaRefreshMs)};
  return @{@"recentTimelineGaps":ruler.recentGaps?:@[],@"startingDevices":@(startingDevices),@"loadMs":timings,@"timelineGapsOver50ms":@(ruler.displayGaps),@"lastTimelineGapMs":@(ruler.lastGapMs),
   @"loadingSamples":@(loadingSamples),@"render":render,@"rollRefreshHz":@(roll.refreshHz),@"bpm":@(engine.transport.bpm()),@"bar":@(p.bar),@"beat":@(p.beat),@"tick":@(p.tick),@"sampler":sampler,@"transportMode":state,@"running":@(mode==Transport::Mode::Playing),@"transportFrame":@(frame),@"midiOn":@(box?box->on.load():0),@"midiOff":@(box?box->off.load():0),
   @"midiDrops":@(input.drops.load()),@"held":@(input.held.load()),@"unmatched":@(input.unmatched.load()),@"resets":@(input.resets.load()),@"midiErrors":@(box?box->failures.load():0),@"peak":@(engine.masterPeak.load()),@"tracks":rows,@"selected":engine.project.selected,@"plugin":au&&au->plugin?au->plugin:@"",@"parameters":@(au?au->params.count:0),@"audio":@(output!=nullptr),@"rate":@(rate),@"frames":@(frames.load()),@"midiSources":@(sources),@"pid":@(getpid()),@"dirty":@(dirty)};
 }
 if([op isEqual:@"select"]){
  require([[engine.project.tracks valueForKey:@"id"] containsObject:q[@"track"]],@"Unknown track");
  [studio focusRow:[[engine.project.tracks valueForKey:@"id"] indexOfObject:q[@"track"]]];
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"quit"]){dispatch_async(dispatch_get_main_queue(),^{[NSApp terminate:nil];});return @{@"ok":@YES};}
 if([op isEqual:@"capture"])return capture([q[@"seconds"] doubleValue]);
 require(au&&au->unit,@"Select an instrument track first");
 if([op isEqual:@"save"]||[op isEqual:@"restore"]){
  require([q[@"slot"] length]<=14,@"Use up to 14 characters for desktop snapshots");
  NSMutableDictionary *request=[q mutableCopy];
  request[@"slot"]=[NSString stringWithFormat:@"D%@X%@",[engine.project.selected stringByReplacingOccurrencesOfString:@"-" withString:@""],q[@"slot"]];
  id r=au->command(request);
  if([op isEqual:@"restore"]){changed(@"Agent restored a track snapshot");}
  return r;
 }
 id r=au->command(q);
 if([op isEqual:@"set"])changed([NSString stringWithFormat:@"Agent   /   %@     Parameter %@ → %@",au->plugin,q[@"id"],r[@"value"]]);
 return r;
}
static bool needsSavePrompt(){
 if(dirty)return true;
 if(!engine.published)return false;
 if(!currentPath||![engine.project.selected isEqual:savedSelection])return true;
 for(unsigned i=0;i<engine.published;i++)if(engine.voices[i]->instrument.unit)return true;
 return false;
}
// Keep presentation work out of the media loader. Page images are optional
// and the arrangement retains only the images it can use at its current scale.
struct ProjectOpen {
 PreparedProject media;
 NSDictionary *pages=nil;
 double pageMs=0;
};
static void installProject(PreparedProject &media,uint64_t expectedRevision){
 require(expectedRevision==documentRevision,@"The session changed during loading. Open the project again to continue.");
 engine.replaceProject(media.project,&media.samples);
 ++documentRevision;
}
static void markSaved(NSString *path){
 currentPath=path;
 savedSelection=engine.project.selected;
 dirty=NO;
 mainWindow.documentEdited=NO;
}
@implementation Studio
-(void)sequence:(id)sender{presentEditor(sender!=editorSwitch||roll.hidden);}
-(void)panic:(id)sender{stopNotes();}
// Recreate views only when the track list changes.
-(void)refresh{[self refreshWithPages:nil scale:1];}
-(void)refreshWithPages:(NSDictionary*)pages scale:(CGFloat)scale{
 [header syncMode];
 titleLabel.stringValue=currentPath?currentPath.lastPathComponent.stringByDeletingPathExtension:@"Untitled session";
 [editorPanel bindSelection];presentEditor(false);
 using namespace Layout;
 CGFloat available=NSHeight(scroll.frame);
 Canvas *list=[[Canvas alloc]initWithFrame:NSMakeRect(0,0,width,std::max(available,engine.project.tracks.count*double(row)))];
 if(!engine.project.tracks.count){
  label(list,@"Start with a sound",NSMakeRect(30,64,500,36),24,graphite);
  label(list,@"Add an instrument or load a sample. Select its track to play from your keyboard.",NSMakeRect(30,110,760,25),14,muted);
 }
 for(unsigned i=0;i<engine.published;i++){
  auto t=engine.project.tracks[i];auto &v=*engine.voices[i];BOOL active=engine.selected()==i;
  auto strip=panel(list,NSMakeRect(0,i*row,width,row),active?paper:casework);
  strip.layer.cornerRadius=0;
  auto select=keyFace(strip,RelayKey::Track,t[@"name"],NSMakeRect(12,4,124,27),@selector(selectRow:),i);
  select.trackNumber=[NSString stringWithFormat:@"%02u",i+1];
  select.state=active;select.toolTip=t[@"name"];
  select.accessibilityLabel=[@"Select " stringByAppendingString:t[@"name"]];
  auto source=cap(strip,v.instrument.unit?@"Editor":v.playing?@"Loop on":@"Loop off",NSMakeRect(10,30,75,26),@selector(play:),i);
  source.toolTip=v.instrument.unit?@"Open instrument":@"Toggle full sample playback independently of the sequencer";
  label(strip,v.instrument.unit?@"AU":@"SAMPLER",NSMakeRect(89,36,95,16),10,muted);
  Monitor *meter=[[Monitor alloc]initWithFrame:NSMakeRect(13,55,187,18)];
  meter.wantsLayer=YES;meter.index=i;meter.toolTip=@"Stereo peak after level and pan, dBFS";[strip addSubview:meter];
  ClipLane *wave=[[ClipLane alloc]initWithFrame:NSMakeRect(sidebar,0,lane,row)];
  wave.index=i;
  [wave seedImage:(__bridge CGImageRef)pages[@(i)] scale:scale];
  wave.wantsLayer=YES;wave.toolTip=@"Select track · Double-click to edit notes";[strip addSubview:wave];
  for(int j=0;j<2;j++){
   NSString *key=j?@"pan":@"gain";
   auto value=[t[key] doubleValue];
   auto slider=[[RelayFader alloc]initWithFrame:NSMakeRect(sidebar+lane+11,16+j*25,99,19) pan:j];
   slider.doubleValue=faderPosition(j,value);slider.tag=2*i+j;
   slider.target=self;slider.action=@selector(slide:);
   slider.continuous=YES;slider.toolTip=j?@"Pan":@"Level (dB)";
   slider.accessibilityLabel=slider.toolTip;[strip addSubview:slider];
   auto readout=label(strip,mixReadout(j,value),NSMakeRect(sidebar+lane+112,19+j*25,46,18),11,graphite);
   readout.font=[NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
   readout.alignment=NSTextAlignmentRight;readout.tag=1000+j;
   NSString *flag=j?@"solo":@"mute";
   auto b=keyFace(strip,j?RelayKey::Solo:RelayKey::Mute,j?@"S":@"M",NSMakeRect(139+j*31,5,26,25),@selector(toggle:),2*i+j);
   b.toolTip=j?@"Solo":@"Mute";b.accessibilityLabel=b.toolTip;
   b.state=[t[flag] boolValue];
  }
 }
 scroll.hasVerticalScroller=NSHeight(list.frame)>available;
 scroll.documentView=list;
 if(engine.selected()!=NSNotFound)[list scrollRectToVisible:NSMakeRect(0,engine.selected()*row,width,row)];
 [ruler advance:nil];
}
-(void)selectRow:(id)sender{[self focusRow:[sender tag]];}
-(void)focusRow:(NSInteger)index{
 if(index<0||index>=engine.published)return;
 auto old=engine.selected();
 for(NSView *strip in scroll.documentView.subviews){
  for(NSView *view in strip.subviews){
   if(![view isKindOfClass:RelayButton.class])continue;
   auto button=(RelayButton*)view;
   if(button.role!=RelayKey::Track)continue;
   if(button.tag==index||button.tag==old){
    BOOL selected=button.tag==index;
    button.state=selected;
    strip.layer.backgroundColor=ink(selected?Layout::paper:Layout::casework).CGColor;
    if(selected)[strip scrollRectToVisible:strip.bounds];
   }
   break;
  }
 }
 if(index==old)return;
 engine.project.selected=engine.project.tracks[index][@"id"];
 engine.focusTrack();
 [editorPanel bindSelection];presentEditor(false);
}
-(void)play:(NSButton*)b{
 auto &v=*engine.voices[b.tag];
 if(v.instrument.unit){
  [self selectRow:b];
  @try{if(!v.window)v.window=v.instrument.editor();else [v.window makeKeyAndOrderFront:nil];}
  @catch(NSException *e){alert(e.reason);}
 }else{
  v.playing=!v.playing;
  if(v.playing)requestTransport(RelayKey::Play);
  b.title=v.playing?@"Loop on":@"Loop off";b.accessibilityLabel=b.title;
  changed(v.playing?@"Full loop enabled":@"Full loop disabled   /   Keyboard chops remain active");
 }
}
-(void)removeTrack:(id)sender{
 NSInteger i=engine.selected();if(i==NSNotFound)return;
 NSAlert *a=[NSAlert new];a.messageText=[@"Remove track “" stringByAppendingFormat:@"%@”?",engine.project.tracks[i][@"name"]];
 [a addButtonWithTitle:@"Cancel"];[a addButtonWithTitle:@"Remove"];
 if([a runModal]!=NSAlertSecondButtonReturn)return;
 @try{
  engine.removeTrack(i);[self refresh];changed(@"Track removed");
 }@catch(NSException *e){alert(e.reason);}
}
-(void)loops:(RelayButton*)key{requestTransport(key.role);}
-(void)slide:(NSSlider*)s{
 auto readout=(NSTextField*)[s.superview viewWithTag:1000+s.tag%2];
 bool pan=s.tag%2;
 double value=mixerValue(pan,s.doubleValue);
 readout.stringValue=mixReadout(pan,value);
 auto t=engine.project.tracks[s.tag/2];t[pan?@"pan":@"gain"]=@(value);
 engine.syncMix(*engine.voices[s.tag/2],t);
 changed([NSString stringWithFormat:@"%@    /    %@  %@",t[@"name"],pan?@"Pan":@"Level (dB)",readout.stringValue]);
}
-(void)toggle:(NSButton*)b{
 auto t=engine.project.tracks[b.tag/2];t[b.tag%2?@"solo":@"mute"]=@(b.state==NSControlStateValueOn);
 engine.syncMix(*engine.voices[b.tag/2],t);changed(@"Updated mix");
}
-(void)add:(NSButton*)b{
 NSString *source=picker.titleOfSelectedItem;
 if(b.tag==1){
  chooseFile(@"sample",^(NSString *path){
   const double sampleRate=rate;
   loadMedia<SampleData>(@"Loading sample…",^(SampleData &sample){
    sample=decodeSample(path,sampleRate);
   },^(SampleData &sample){
    engine.addTrack(path,@"sample",&sample);
    changed([@"Added   /   " stringByAppendingString:path.lastPathComponent]);[self refresh];
   });
  });
  return;
 }
 if(!source)return;
 @try{engine.addTrack(source,@"instrument");changed([@"Added   /   " stringByAppendingString:source.lastPathComponent]);[self refresh];}
 @catch(NSException *e){alert(e.reason);}
}
-(BOOL)write:(NSString*)path{
 @try{
  engine.saveProject(path);++documentRevision;markSaved(path);
  titleLabel.stringValue=path.lastPathComponent.stringByDeletingPathExtension;
  activity.stringValue=[@"Saved   /   " stringByAppendingString:path];return YES;
 }@catch(NSException *e){alert(e.reason);return NO;}
}
-(BOOL)saveAs:(id)sender{
 NSSavePanel *p=[NSSavePanel savePanel];p.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"relayproject"]];
 p.nameFieldStringValue=@"Session.relayproject";
 return [p runModal]==NSModalResponseOK&&[self write:p.URL.path];
}
-(BOOL)save:(id)sender{return currentPath?[self write:currentPath]:[self saveAs:sender];}
-(BOOL)canLeave{
 if(!needsSavePrompt())return YES;
 NSAlert *a=[NSAlert new];a.messageText=@"Save this session before leaving?";
 a.informativeText=@"Instrument editor changes may not be marked as unsaved.";
 [a addButtonWithTitle:@"Save"];[a addButtonWithTitle:@"Cancel"];[a addButtonWithTitle:@"Discard"];
 NSInteger choice=[a runModal];return choice==NSAlertThirdButtonReturn||(choice==NSAlertFirstButtonReturn&&[self save:nil]);
}
-(void)loadProject:(NSString*)path{
 if(loadingSamples){alert(@"Finish loading samples before changing projects.");return;}
 if(![self canLeave])return;
 const auto revision=documentRevision;
 const double sampleRate=rate;
 const CGFloat scale=std::max(1.,mainWindow.backingScaleFactor);
 const unsigned capacity=unsigned(ceil(NSHeight(scroll.contentView.bounds)/Layout::row));
 loadMedia<ProjectOpen>(@"Loading project…",^(ProjectOpen &job){
  job.media.read(path,sampleRate);
  double start=CACurrentMediaTime();
  job.pages=initialPages(job.media.project,job.media.samples,sampleRate,scale,capacity);
  job.pageMs=(CACurrentMediaTime()-start)*1000;
 },^(ProjectOpen &job){
  markLoad(@"install");
  installProject(job.media,revision);
  mediaInstallMs=(CACurrentMediaTime()-lastLoadTime)*1000;
  mediaReadMs=job.media.readMs;mediaDecodeMs=job.media.decodeMs;mediaPageMs=job.pageMs;
  markSaved(path);
  double start=CACurrentMediaTime();
  activity.stringValue=path?:@"New session";[self refreshWithPages:job.pages scale:scale];
  mediaRefreshMs=(CACurrentMediaTime()-start)*1000;
  markLoad(@"refresh");refreshTime=lastLoadTime;firstDisplayMs=0;
 });
}
-(void)openProject:(NSButton*)sender{
 if(sender.tag==1){[self loadProject:nil];return;}
 chooseFile(@"project",^(NSString *path){
  [self loadProject:path];
 });
}
-(BOOL)windowShouldClose:(NSWindow*)sender{[NSApp terminate:nil];return NO;}
-(NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)app{
 if(![self canLeave])return NSTerminateCancel;
 if(fileChooser.running)[fileChooser terminate];
 // Dispose plug-ins while their runtimes and AppKit are still alive.
 // A static Engine destructor runs after plug-in exit handlers may have run.
 if(midi){MIDIClientDispose(midi);midi=0;}
 if(output){
  AudioOutputUnitStop(output);
  AudioUnitUninitialize(output);
  AudioComponentInstanceDispose(output);
  output=nullptr;
 }
 engine.shutdown();
 return NSTerminateNow;
}
@end
// Scope shortcuts to the project window, leaving AU editors and sheets alone.
@interface RelayProjectWindow:NSWindow
@end
@implementation RelayProjectWindow
-(void)sendEvent:(NSEvent*)event{
 if(event.type==NSEventTypeKeyDown &&
    [event.charactersIgnoringModifiers isEqualToString:@" "] &&
    !(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagOption|
                             NSEventModifierFlagControl|NSEventModifierFlagShift|NSEventModifierFlagFunction)) &&
    !self.attachedSheet && ![self.firstResponder isKindOfClass:NSText.class]){
  if(!event.isARepeat)requestTransport(engine.transport.running()?RelayKey::Pause:RelayKey::Play);
  return;
 }
 [super sendEvent:event];
}
@end
static NSArray<NSString*> *instrumentNames(){
 NSMutableArray *names=[NSMutableArray array];
 NSString *dir=@"/Library/Audio/Plug-Ins/Components";
 for(NSString *file in [[[NSFileManager defaultManager]contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]){
  if(![file.pathExtension isEqual:@"component"])continue;
  NSDictionary *meta=[[NSBundle bundleWithPath:[dir stringByAppendingPathComponent:file]].infoDictionary[@"AudioComponents"] firstObject];
  if([meta[@"type"] isEqual:@"aumu"])[names addObject:file.stringByDeletingPathExtension];
 }
 return [names copy];
}
static void discoverInstruments(NSPopUpButton *menu){
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   double start=CACurrentMediaTime();
   NSArray *names=instrumentNames();
   double elapsed=CACurrentMediaTime()-start;
   dispatch_async(dispatch_get_main_queue(),^{
    discoveryMs=elapsed*1000;
    [menu addItemsWithTitles:names];
    if([menu itemWithTitle:@"Serum2"])[menu selectItemWithTitle:@"Serum2"];
    updateDeviceControls();
   });
  }
 });
}
static void buildWindow(){
 using namespace Layout;
 CGFloat height=std::clamp(NSScreen.mainScreen.visibleFrame.size.height-38,640.,764.);
 mainWindow=[[RelayProjectWindow alloc]initWithContentRect:NSMakeRect(0,0,width,height) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
 mainWindow.title=@"Relay";mainWindow.delegate=studio;mainWindow.releasedWhenClosed=NO;
 mainWindow.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
 Canvas *v=panel(nil,NSMakeRect(0,0,width,height),casework);mainWindow.contentView=v;
 v.layer.cornerRadius=0;
 header=[[TransportPanel alloc]initWithFrame:NSMakeRect(0,0,width,64)];[v addSubview:header];
 label(header,@"RELAY",NSMakeRect(18,15,96,32),23,graphite);
 titleLabel=label(header,@"",NSMakeRect(119,22,214,25),14,muted);
 auto clockLabel=[[TransportClock alloc]initWithFrame:NSMakeRect(339,12,132,40)];
 clockLabel.position=@"001.1.000";[header addSubview:clockLabel];
 constexpr RelayKey roles[]={RelayKey::Play,RelayKey::Pause,RelayKey::Stop};
 for(int i=0;i<3;i++){
  auto b=keyFace(header,roles[i],(@[@"Play",@"Pause",@"Stop"])[i],NSMakeRect(488+52*i,13.5,46,37),@selector(loops:));
  b.toolTip=b.title;
 }
 auto speed=label(header,@"",NSMakeRect(658,17,123,32),20,graphite);
 master=label(header,@"",NSMakeRect(780,23,257,24),13,graphite);master.alignment=NSTextAlignmentRight;
 picker=[[SelectorKey alloc]initWithFrame:NSMakeRect(12,71,160,29) pullsDown:NO];
 [v addSubview:picker];
 instrumentButton=cap(v,@"+ Instrument",NSMakeRect(175,69,104,31),@selector(add:),0);
 if(desktop)discoverInstruments(picker);
 sampleButton=cap(v,@"+ Sample…",NSMakeRect(281,69,96,31),@selector(add:),1);
 cap(v,@"Remove",NSMakeRect(379,69,73,31),@selector(removeTrack:));
 editorSwitch=cap(v,@"Sequencer",NSMakeRect(469,69,106,31),@selector(sequence:));
 cap(v,@"Panic",NSMakeRect(580,69,60,31),@selector(panic:)).keyEquivalent=@"\033";
 newButton=cap(v,@"New",NSMakeRect(744,69,57,31),@selector(openProject:),1);
 openButton=cap(v,@"Open…",NSMakeRect(804,69,78,31),@selector(openProject:));
 cap(v,@"Save",NSMakeRect(884,69,64,31),@selector(save:)).keyEquivalent=@"s";
 cap(v,@"Save As…",NSMakeRect(950,69,96,31),@selector(saveAs:));
 ruler=[[Ruler alloc]initWithFrame:NSMakeRect(0,top-25,width,24)];[v addSubview:ruler];
 scroll=[[TrackList alloc]initWithFrame:NSMakeRect(0,top,width,height-top-324)];
 scroll.contentView=[[TrackViewport alloc]initWithFrame:scroll.bounds];
 scroll.hasHorizontalScroller=NO;
 scroll.horizontalScrollElasticity=NSScrollElasticityNone;
 scroll.verticalScrollElasticity=NSScrollElasticityNone;
 scroll.drawsBackground=NO;scroll.hasVerticalScroller=NO;scroll.scrollerStyle=NSScrollerStyleOverlay;[v addSubview:scroll];
 editorPanel=[[SliceEditor alloc]initWithFrame:NSMakeRect(0,height-323,width,287)];
 editorPanel.wantsLayer=YES;editorPanel.layer.backgroundColor=ink(paper).CGColor;
 roll=[[PianoRoll alloc]initWithFrame:editorPanel.frame];
 [v addSubview:roll];animateEditor(roll,@selector(updateCursor:));
 [editorPanel prepareControls];
 [v addSubview:editorPanel];animateEditor(editorPanel,@selector(updateCursor:));
 auto counts=label(v,@"",NSMakeRect(12,height-26,221,20),11,muted);
 activity=label(v,@"Session ready",NSMakeRect(238,height-27,571,20),12,graphite);
 auto load=label(v,@"",NSMakeRect(811,height-27,231,20),12,muted);
 load.alignment=NSTextAlignmentRight;
 animateEditor(ruler,@selector(advance:));
 load.toolTip=@"Average render time as a fraction of buffer duration. Overruns since launch.";
 [studio refresh];
 auto displayTimer=[NSTimer timerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *timer){
  if(!roll.hidden)[roll tick];
  if(!(mainWindow.occlusionState&NSWindowOcclusionStateVisible))return;
  auto overruns=renderStats.overruns.load();
  updateLabel(load,[NSString stringWithFormat:@"DSP  %.1f%%     /     %llu overruns",renderStats.loadPermille.load()/10.,overruns]);
  if(overruns&&![load.textColor isEqual:ink(0xac4011)])load.textColor=ink(0xac4011);
  [editorPanel tick];
  auto box=input.selected.load()?&engine.current()->port:nullptr;
  auto pos=BeatClock{rate,double(engine.transport.bpm())}.position(uint64_t(displayedFrame()));
  NSString *position=[NSString stringWithFormat:@"%03llu.%u.%03u",pos.bar,pos.beat,pos.tick];
  if(![position isEqual:clockLabel.position]){
   clockLabel.position=position;clockLabel.needsDisplay=YES;
  }
  updateLabel(speed,[NSString stringWithFormat:@"%u BPM",engine.transport.bpm()]);
  updateLabel(counts,box?[NSString stringWithFormat:@"MIDI   %u on   /   %u off",box->on.load(),box->off.load()]:@"No MIDI target");
  updateLabel(master,startingDevices?@"Connecting audio…":output?[NSString stringWithFormat:@"MASTER    %.1f dBFS",20*log10(std::max(.00001f,engine.masterPeak.load()))]:@"Audio unavailable   /   Reopen Relay to retry");
  NSRect visible=scroll.documentVisibleRect;
  for(NSView *row in [scroll.documentView subviews]){
   if(!NSIntersectsRect(row.frame,visible))continue;
   for(NSView *m in row.subviews)if([m isKindOfClass:Monitor.class])[(Monitor*)m tick];
  }
  for(unsigned i=0;i<engine.published;i++)if(engine.voices[i]->error.load())master.stringValue=[NSString stringWithFormat:@"Track %d render error %d",i+1,engine.voices[i]->error.load()];
 }];
 // Event tracking switches run-loop modes during scrolling and slider drags.
 [NSRunLoop.mainRunLoop addTimer:displayTimer forMode:NSRunLoopCommonModes];
}
// A callback may run during device setup but cannot access the unpublished engine.
static void startDevices(){
 startingDevices=true;
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   double start=CACurrentMediaTime(),sampleRate=0,outputMs=0;
   // During hardware startup callbacks may run immediately. Hold exclusive
   // access until the main queue publishes the new rate and device handles.
   auto startup=std::make_shared<RenderAccess::Claim>(renderAccess);
   AudioUnit unit=nullptr;
   MIDIClientRef client=0;MIDIPortRef port=0;int count=0;
   NSString *failure=nil;
   @try{
    require(bool(*startup),@"Audio engine is busy");
    prepareAudio(unit,sampleRate);
    connectMIDI(client,port,count);
    double begin=CACurrentMediaTime();
    check(AudioOutputUnitStart(unit),@"Start audio");
    outputMs=(CACurrentMediaTime()-begin)*1000;
   }@catch(NSException *e){
    if(unit)AudioComponentInstanceDispose(unit);
    unit=nullptr;failure=e.reason;
   }
   double elapsed=CACurrentMediaTime()-start;
   dispatch_async(dispatch_get_main_queue(),^{
    deviceMs=elapsed*1000;
    midi=client;inputPort=port;sources=count;
    startOutputMs=outputMs;
    if(unit){setDeviceRate(sampleRate);output=unit;}
    else activity.stringValue=failure?:@"Audio unavailable";
    (*startup).release();
    markLoad(@"devices ready");
    startingDevices=false;
    updateDeviceControls();
   });
  }
 });
}
static int desktopMain(){
 launchTime=CACurrentMediaTime();markLoad(@"launch");
 [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
 desktop=true;umask(0077);
 NSString *base=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
 root=[base stringByAppendingPathComponent:@".local/session"];
 [[NSFileManager defaultManager]createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
 int fd=open(local(@"host.lock").fileSystemRepresentation,O_CREAT|O_RDWR|O_CLOEXEC,0600);
 if(fd<0||flock(fd,LOCK_EX|LOCK_NB)){alert(@"Relay is already running or the session is unavailable.");return 1;}
 [[NSFileManager defaultManager]removeItemAtPath:local(@"request.json") error:nil];
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 NSMenu *menu=[NSMenu new];NSMenuItem *item=[menu addItemWithTitle:@"Relay" action:NULL keyEquivalent:@""];
 item.submenu=[NSMenu new];[item.submenu addItemWithTitle:@"Quit Relay" action:@selector(terminate:) keyEquivalent:@"q"];
 NSMenuItem *edit=[menu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""];
 edit.submenu=[[NSMenu alloc]initWithTitle:@"Edit"];
 [edit.submenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
 [edit.submenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
 [edit.submenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
 NSApp.mainMenu=menu;
 startDevices();
 double start=CACurrentMediaTime();
 buildWindow();updateDeviceControls();
 [mainWindow center];[mainWindow makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
 windowMs=(CACurrentMediaTime()-start)*1000;
 serve(desktopCommand);[NSApp run];return 0;
}
