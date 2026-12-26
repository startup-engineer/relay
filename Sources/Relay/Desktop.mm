#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Engine.h"
#include "SongEnd.h"
#include "OfflineRender.mm"
#include <sys/file.h>
#include <sys/stat.h>

#import "../Controls/RelayControls.h"
using RelayStyle::ink;
@interface RelayLabel:NSTextField
@property unsigned tone;
@end
@implementation RelayLabel
@end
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
 RelayLabel *l=[RelayLabel labelWithString:text];l.tone=color;l.frame=r;
 l.font=[NSFont systemFontOfSize:size weight:size>=15?NSFontWeightSemibold:NSFontWeightMedium];
 l.textColor=ink(color);l.lineBreakMode=NSLineBreakByTruncatingMiddle;[v addSubview:l];return l;
}
static constexpr unsigned mint=RelayStyle::Note,white=RelayStyle::Text,dim=RelayStyle::Secondary,bg=RelayStyle::Surface;
static NSTextField *activity,*masterLabel,*titleLabel;
static NSWindow *mainWindow;
static NSTextField *issueLabel;
static double issueUntil;
static void showIssue(NSString *message){
 activity.stringValue=message;
 issueLabel.stringValue=message;issueLabel.toolTip=message;
 issueLabel.hidden=NO;titleLabel.hidden=YES;
 issueUntil=CACurrentMediaTime()+4;
}
static RelayButton *themeKey,*followKey,*closeEditor;
static NSPopUpButton *picker;
static void expect(bool valid,NSString *code,NSString *reason){
 if(!valid)@throw [NSException exceptionWithName:@"Control" reason:reason userInfo:@{@"code":code}];
}
#include "ProjectFile.h"
static ProjectFile::Lease currentFile;
static NSString *currentPath,*savedSelection;
static BOOL dirty;
static NSDictionary *regionSelection;
static NSData *savedBytes;
static uint64_t documentRevision;
static void updateSamplerUndo();
static void notifyChange(NSString *message,bool edited){
 ++documentRevision;updateSamplerUndo();dirty=edited;mainWindow.documentEdited=edited;activity.stringValue=message;
}
#include "ArrangementHistory.mm"
static void alert(NSString *message){
 NSAlert *a=[NSAlert new];a.messageText=@"Relay";a.informativeText=message;[a runModal];
}
static void updateLabel(NSTextField *field,NSString *text){
 if(![field.stringValue isEqualToString:text])field.stringValue=text;
}
static bool startingDevices=false,agentSaving=false;
static NSButton *instrumentButton,*sampleButton;
static bool canStartImport();
static void updateDeviceControls();
#include "SampleLoader.mm"
#include "FileChooser.mm"

static bool canStartImport(){
 return !startingDevices&&!fileChooser&&!loadingSamples&&!agentSaving;
}
#include "StereoPath.mm"
#include "ClipCue.mm"
// Keyboard edit focus is explicit. MIDI routing and the playback cue alone
// never authorize an edit. A restored track gets a new port even on undo.
struct EditFocus {
 enum Kind {None,Title,Audio,Midi,Note} kind=None;
 uint64_t port=0;
 NSString *clip=nil;
};
static EditFocus editFocus;
static void focusEdit(EditFocus::Kind kind,unsigned index,NSString *clip=nil){
 editFocus={kind,engine.voices[index]->port.id,clip};
}
#include "RangeState.mm"
static bool trackArmed(unsigned i){return i<engine.voices.size()&&engine.voices[i]->armed;}
#include "RecordingState.mm"
#include "Hardware.mm"
#include "Monitor.mm"
static Monitor *masterMeter;
#include "Playhead.mm"
#include "Motion.mm"
#include "Arrangement.mm"
#include "SliceEditor.mm"
static void commitMidi(unsigned i,NSDictionary *lane,NSString *focus,HistoryEdit edit={});
static void refreshDevices();
static RelayButton *devicesTab;
static Canvas *devicePanel;
static bool showingDevices(){return devicePanel&&!devicePanel.hidden;}
#include "PianoRoll.mm"
static NSDictionary *lastExternalAction();
#include "Diagnostics.mm"
@interface Studio:NSObject<NSApplicationDelegate,NSWindowDelegate,NSMenuItemValidation>{
 TransportClock *clockLabel;
 Canvas *tools;
 NSTextField *speed;
 MidiIndicator *midiLight;
 Diagnostics *diagnostics;
 double nextMeterUpdate;
}
-(void)refresh;
-(void)importSample:(NSString*)path client:(NSString*)client completion:(MediaCompletion)done;
-(void)importInstrument:(NSString*)source client:(NSString*)client completion:(MediaCompletion)done;
-(void)importProject:(NSString*)path completion:(MediaCompletion)done;
-(void)focusRow:(NSInteger)index;
-(void)performEdit:(NSMenuItem*)item;
-(void)navigate:(NSMenuItem*)item;
-(void)followTimeline:(id)sender;
-(void)removeTrack:(id)sender;
-(BOOL)saveAs:(id)sender;
-(BOOL)save:(id)sender;
@end
static Studio *studio;
static void stopNotes(){
 input.panic=true;
 for(unsigned i=0;i<engine.voices.size();i++)if(auto &sampler=engine.voices[i]->sampler)sampler->stop();
 activity.stringValue=@"Panic   /   Released MIDI notes and sustain";
}
#include "SequenceControl.mm"
static NSString *const renderBackend=@"rust";
static NSString *projectRevision();
static id desktopCommand(NSDictionary *q);
static void clearClipboard();
static id legacyCommand(NSDictionary *q,NSString *client=nil){
 NSString *op=q[@"op"];
 auto track=engine.current();
 auto au=track?&track->instrument:nullptr;
 if([op isEqual:@"clip"]||[op isEqual:@"clip-set"]||[op isEqual:@"clip-double"])return clipCommand(q,client);
 if([op isEqual:@"seek"]){
  require(!isRecording(),@"Finish recording before seeking");
  require(integerIn(q[@"tick"],0,UINT32_MAX),@"Provide a nonnegative timeline tick");
  BeatClock clock{rate,double(engine.transport.bpm())};
  require(engine.transport.seek(clock.frame([q[@"tick"] unsignedIntValue])),@"Position outside seek range");
  clipCue={};clearRange();
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"tempo"]){
  require(integerIn(q[@"bpm"],30,300),@"Use an integer tempo from 30 to 300");
  changeTempo([q[@"bpm"] unsignedIntValue],{client});
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"play"]||[op isEqual:@"pause"]||[op isEqual:@"stop"]){
  requestTransport([op isEqual:@"play"]?RelayKey::Play:[op isEqual:@"pause"]?RelayKey::Pause:RelayKey::Stop);
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"panic"]){stopNotes();return @{@"ok":@YES};}
 if([op isEqual:@"status"]||[op isEqual:@"tracks"]){
  const auto sources=midiSourceCount.load();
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
  return @{@"instance":instanceInfo(),@"loopBrace":loopBrace,@"streamPrimingBlocks":@(engine.delayedBlocks.load()),@"audioInput":inputState(),@"recording":recordingState(),@"backend":renderBackend,@"revision":projectRevision(),@"path":currentPath?:@"",@"recentTimelineGaps":uiStats.recent?:@[],@"startingDevices":@(startingDevices),
   @"loadMs":uiStats.timings(),@"uiStages":uiStats.stageStats(),@"workerStages":workerStages?:@{},@"timelineGapsOver50ms":@(uiStats.gaps),@"lastTimelineGapMs":@(uiStats.lastGap),
   @"choosingFile":@(fileChooser!=nil),@"loadingSamples":@(loadingSamples),@"render":render,@"rollRefreshHz":@(roll.refreshHz),@"bpm":@(engine.transport.bpm()),@"bar":@(p.bar),@"beat":@(p.beat),@"tick":@(p.tick),@"sampler":sampler,@"transportMode":state,@"running":@(mode==Transport::Mode::Playing),@"transportFrame":@(frame),@"midiOn":@(box?box->on.load():0),@"midiOff":@(box?box->off.load():0),
   @"midiDrops":@(input.drops.load()),@"held":@(input.held.load()),@"unmatched":@(input.unmatched.load()),@"resets":@(input.resets.load()),@"midiErrors":@(box?box->failures.load():0),@"peak":@(engine.masterPeak.load()),@"tracks":rows,@"selected":engine.project.selected,@"plugin":au&&au->plugin?au->plugin:@"",@"parameters":@(au?au->params.count:0),@"audio":@(engine.audio.available()),@"audioRestartError":@(engine.audio.restartError),@"rate":@(rate),@"frames":@(frames.load()),@"midiSources":@(sources),@"pid":@(getpid()),@"dirty":@(dirty)};
 }
 if([op isEqual:@"select"]){
  require([[engine.project.tracks valueForKey:@"id"] containsObject:q[@"track"]],@"Unknown track");
  [studio focusRow:[[engine.project.tracks valueForKey:@"id"] indexOfObject:q[@"track"]]];
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"quit"]){require(!recording,@"Finish the take first");dispatch_async(dispatch_get_main_queue(),^{[NSApp terminate:nil];});return @{@"ok":@YES};}
 if([op isEqual:@"capture"]){
  require(!engine.audio.restartError,@"Audio offline. Press Play to retry.");
  return capture([q[@"seconds"] doubleValue]);
 }
 require(au&&au->unit,@"Select an instrument track first");
 if([op isEqual:@"save"]||[op isEqual:@"restore"]){
  require(!au->automation,@"Disable instrument automation before using snapshots");
  require([q[@"slot"] isKindOfClass:NSString.class]&&[q[@"slot"] length]&&[q[@"slot"] length]<=14,@"Use up to 14 characters for desktop snapshots");
  NSMutableDictionary *request=[q mutableCopy];
  request[@"slot"]=[NSString stringWithFormat:@"D%@X%@",[engine.project.selected stringByReplacingOccurrencesOfString:@"-" withString:@""],q[@"slot"]];
  id r=au->command(request);
  if([op isEqual:@"restore"]){
   // A preset replaces the device's parameter namespace, even if an old
   // value happens to match. Other tracks and independent edits stay valid.
   for(NSUInteger i=history.undo.count;i>0;--i){
    auto step=history.undo[i-1];
    if([step.kind isEqual:@"parameter"]&&![step.patch[@"device"] length]&&[step.patch[@"track"] isEqual:engine.project.selected])
     history.remove(history.undo,i-1);
   }
   changed(@"Agent restored a track snapshot");
  }
  return r;
 }
 return au->command(q);
}
static bool needsSavePrompt(){
 if(recording||dirty)return true;
 if(!engine.voices.size())return false;
 if(!currentPath||![engine.project.selected isEqual:savedSelection])return true;
 for(unsigned i=0;i<engine.voices.size();i++)if(engine.voices[i]->instrument.unit||!engine.voices[i]->rack.devices.empty())return true;
 return false;
}
// Keep presentation work out of the media loader. Page images are optional
// and the arrangement retains only the images it can use at its current scale.
struct ProjectOpen {
 ProjectFile::Lease file;
 PreparedProject media;
 NSDictionary *pages=nil;
 bool dark=false;
 double pageMs=0;
};
static void installProject(PreparedProject &media,uint64_t expectedRevision){
 require(expectedRevision==documentRevision,@"The session changed during loading. Open the project again to continue.");
 engine.installGraph(media.project,media.staged);
 engine.deviceInput.close();
 loopBrace=braceState(0,BeatClock::bar,false);refreshBrace();lastRecording.reset();
 clearClipboard();history.reset();editFocus={};regionSelection=nil;clipCue={};clearRange();
 ++documentRevision;
}
static void markSaved(NSString *path,NSData *bytes=nil,ProjectFile::Lease file={}){
 currentFile=std::move(file);
 history.saved=history.undo.count;
 savedBytes=bytes;
 currentPath=path;
 savedSelection=engine.project.selected;
 dirty=NO;
 mainWindow.documentEdited=NO;
}
static void finishSave(NSString *path,NSData *data,ProjectFile::Lease file){
 ++documentRevision;
 markSaved(path,data,std::move(file));
 titleLabel.stringValue=path.lastPathComponent.stringByDeletingPathExtension;
 activity.stringValue=@"Project saved";
}
static void refreshAutomation(unsigned index);
static void presentAutomation(NSDictionary *q);
#include "AgentControl.mm"
static void clearClipboard(){ArrangementEdit::clipboard={};}
#include "RecordingUI.mm"
#include "AutomationUI.mm"
#include "ColorUI.mm"
#include "SendUI.mm"
#include "CreateUI.mm"
#include "RegionUI.mm"
#include "MidiUI.mm"
#include "RangeUI.mm"
#include "DeviceUI.mm"
#include "EditCommands.mm"
#include "Navigation.mm"
#include "SelectionKeys.mm"
static void redrawTheme(NSView *view){
 if([view isKindOfClass:RelayLabel.class]){
  RelayLabel *field=(RelayLabel*)view;
  field.textColor=ink(field.tone);
 }
 view.needsDisplay=YES;
 for(NSView *child in view.subviews)redrawTheme(child);
}
@implementation Studio
-(void)showDiagnostics:(id)sender{
 if(diagnostics.shown){[diagnostics performClose:sender];return;}
 diagnostics.appearance=mainWindow.appearance;
 redrawTheme(diagnostics.contentViewController.view);
 [diagnostics refreshStats];
 [diagnostics showRelativeToRect:midiLight.bounds ofView:midiLight preferredEdge:NSRectEdgeMaxY];
}
-(void)sequence:(id)sender{presentEditor(sender==editorSwitch,false,sender==devicesTab);}
-(void)showDevices:(id)sender{if(engine.current())presentEditor(false,false,true);}
-(void)panic:(id)sender{stopNotes();}
// Recreate views only when the track list changes.
-(void)refresh{[self refreshWithPages:nil scale:1];}
-(void)refreshWithPages:(NSDictionary*)pages scale:(CGFloat)scale{
 if(headless)return;
 auto timing=uiStats.measure(DesktopStats::Refresh);
 cancelMotion();
 scroll.rows=nil; // Ignore bounds notifications until the new document is positioned.
 if(pages){firstSend=0;[automationChoices removeAllObjects];}
 bindSendColumns();
 if(pages){previousZoom.reset();ruler.following=NO;[ruler setViewport:Timeline{}];}
 [header syncMode];
 titleLabel.stringValue=currentPath?currentPath.lastPathComponent.stringByDeletingPathExtension:@"Untitled session";
 [editorPanel bindSelection];presentEditor(false,false,showingDevices());
 using namespace Layout;
 CGFloat available=NSHeight(scroll.frame);
 CGFloat listWidth=scroll.contentSize.width;
 Canvas *list=[[ArrangementSurface alloc]initWithFrame:NSMakeRect(0,0,listWidth,std::max(available,engine.project.tracks.count*double(row)))];
 if(!engine.project.tracks.count)showCreateActions(list);
 NSInteger selected=engine.selected();
 bool solo=anySolo(engine.voices);
 NSMutableArray<TrackStrip*> *rows=[NSMutableArray arrayWithCapacity:engine.voices.size()];
 for(unsigned i=0;i<engine.voices.size();i++){
  TrackStrip *strip=[[TrackStrip alloc]initWithIndex:i width:listWidth];
  [strip showSelection:i==selected];
  strip.wave.quiet=quietLane(*engine.voices[i],solo);
  [strip.wave seedImage:(__bridge CGImageRef)pages[@(i)] scale:scale];
  [list addSubview:strip];
  [rows addObject:strip];
 }
 scroll.documentView=list;
 updateDeviceControls();
 if(selected!=NSNotFound)[list scrollRectToVisible:rows[selected].frame];
 scroll.rows=rows;
 [scroll prepareVisibleRows:nil];
 [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
}
-(void)selectRow:(id)sender{
 NSInteger i=[sender tag];
 [self focusRow:i];
 if(i>=0&&i<scroll.rows.count&&[sender isKindOfClass:RelayButton.class]&&
    ((RelayButton*)sender).role==RelayKey::Track&&[sender superview]==scroll.rows[i]){
  selectRegion(nil);
  focusEdit(EditFocus::Title,i);
 }
}
-(void)focusRow:(NSInteger)index{
 if(index<0||index>=engine.voices.size())return;
 cancelMotion(ruler);cancelMotion(editorPanel);
 auto old=engine.selected();
 if(old!=NSNotFound&&old!=index)[scroll.rows[old] showSelection:NO];
 TrackStrip *strip=scroll.rows[index];
 [strip showSelection:YES];
 [strip scrollRectToVisible:strip.bounds];
 if(index==old)return;
 editFocus={};
 ++documentRevision;
 engine.project.selected=engine.project.tracks[index][@"id"];
 engine.focusTrack();
 [editorPanel bindSelection];presentEditor(false,false,showingDevices());
}
-(void)play:(NSButton*)b{
 auto &v=*engine.voices[b.tag];
 if(v.instrument.unit){
  [self selectRow:b];
  @try{showPlugin(v,true);}
  @catch(NSException *e){alert(e.reason);}
 }else{
  if(v.isReturn||v.regions.active)return;
  applyMix(unsigned(b.tag),@{@"loopEnabled":@(!v.playing)},{});
  [scroll.rows[b.tag] syncMix];
  activity.stringValue=v.playing?@"Source enabled":@"Source disabled   /   Keyboard chops remain active";
 }
}
-(void)removeTrack:(id)sender{
 NSInteger i=engine.selected();if(i==NSNotFound)return;
 auto revision=documentRevision;
 NSAlert *a=[NSAlert new];a.messageText=[@"Remove track “" stringByAppendingFormat:@"%@”?",engine.project.tracks[i][@"name"]];
 [a addButtonWithTitle:@"Cancel"];[a addButtonWithTitle:@"Remove"];
 if([a runModal]!=NSAlertSecondButtonReturn)return;
 @try{
  checkRevision(revision);
  removeProjectTrack(unsigned(i),{});
  editFocus={};
 }@catch(NSException *e){alert(e.reason);}
}
-(void)followTimeline:(id)sender{
 cancelMotion(ruler);ruler.following=!ruler.following;
 [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:YES];
}
-(void)closeEditorPanel:(id)sender{
 presentEditor(!roll.hidden,!roll.hidden||!editorPanel.hidden||showingDevices());
}
-(void)toggleTheme:(id)sender{
 bool dark=!RelayStyle::dark();
 if(desktop)[NSUserDefaults.standardUserDefaults setBool:dark forKey:@"RelayDark"];
 RelayStyle::setDark(dark);
 mainWindow.appearance=[NSAppearance appearanceNamed:dark?NSAppearanceNameDarkAqua:NSAppearanceNameAqua];
 themeKey.title=dark?@"☀":@"☾";
 mainWindow.contentView.layer.backgroundColor=ink(Layout::casework).CGColor;
 editorPanel.layer.backgroundColor=ink(Layout::paper).CGColor;
 for(TrackStrip *strip in scroll.rows){
  [strip showSelection:strip.wave.index==engine.selected()];
  ++engine.voices[strip.wave.index]->laneRevision;
 }
 redrawTheme(mainWindow.contentView);
}
-(void)toggleLoop:(id)sender{performRangeAction(@"toggle");refreshBrace();}
-(void)loops:(RelayButton*)key{requestTransport(key.role);}
-(void)pageSends:(id)sender{
 firstSend+=2;
 bindSendColumns();
}
-(void)slide:(RelayFader*)s{
 bool pan=s.tag%2;
 double value=mixerValue(pan,s.doubleValue);
 s.readout=mixReadout(pan,value);
 @try{applyMix(s.tag/2,@{(pan?@"pan":@"gain"):@(value)},{nil,nil,false,s.editGesture});}
 @catch(NSException *e){[scroll.rows[s.tag/2] syncMix];showIssue(e.reason);}
}
-(void)toggle:(NSButton*)b{
 @try{applyMix(b.tag/2,@{(b.tag%2?@"solo":@"mute"):@(b.state==NSControlStateValueOn)},{});}
 @catch(NSException *e){[scroll.rows[b.tag/2] syncMix];showIssue(e.reason);}
}
-(void)importSample:(NSString*)path client:(NSString*)client completion:(MediaCompletion)done{
 const double sampleRate=rate;
 const auto revision=documentRevision;
 loadMedia<SampleData>(@"Loading sample…",^(SampleData &sample){
  sample=decodeSample(path,sampleRate);
 },^(SampleData &sample){
  if(done)checkRevision(revision);
  auto row=[RelayProject newTrack:path kind:@"sample"];
  insertProjectTrack(row,engine.prepareTrack(row,&sample),{client});
 },done);
}
-(void)addSample:(id)sender{
 if(!canCreateTrack(_cmd))return;
 chooseFile(@"sample",^(NSString *path){[self importSample:path client:nil completion:nil];});
}
-(void)importInstrument:(NSString*)source client:(NSString*)client completion:(MediaCompletion)done{
 const auto revision=documentRevision;
 const double sampleRate=rate;
 auto row=[RelayProject newTrack:source kind:@"instrument"];
 using PendingTrack=std::unique_ptr<Track>;
 loadMedia<PendingTrack>(@"Loading instrument…",^(PendingTrack &track){
  track=engine.prepareTrack(row,nullptr,sampleRate);
 },^(PendingTrack &track){
  checkRevision(revision);
  insertProjectTrack(row,std::move(track),{client});
 },done);
}
-(void)addInstrument:(id)sender{
 if(!canCreateTrack(_cmd))return;
 NSString *source=picker.titleOfSelectedItem;
 if(!source)return;
 @try{[self importInstrument:source client:nil completion:nil];}
 @catch(NSException *e){alert(e.reason);}
}
-(BOOL)write:(NSString*)path{
 @try{
  if(recording){showIssue(@"Finish or discard the take before saving");return NO;}
  if(agentSaving){alert(@"A project save is in progress.");return NO;}
  NSData *data=engine.projectData();
  ProjectSave save;
  save.stage(path,data,currentFile,[path isEqual:currentPath]?savedBytes:nil,false);
  finishSave(path,data,save.publish());
  return YES;
 }@catch(NSException *e){alert(e.reason);return NO;}
}
-(BOOL)saveAs:(id)sender{
 NSSavePanel *p=[NSSavePanel savePanel];p.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"relayproject"]];
 p.nameFieldStringValue=@"Session.relayproject";
 return [p runModal]==NSModalResponseOK&&[self write:p.URL.path];
}
-(BOOL)save:(id)sender{return currentPath?[self write:currentPath]:[self saveAs:sender];}
-(BOOL)canLeave{
 if(recording){showIssue(@"Finish or discard the take before leaving");return NO;}
 if(!needsSavePrompt())return YES;
 NSAlert *a=[NSAlert new];a.messageText=@"Save this session before leaving?";
 a.informativeText=@"Instrument editor changes may not be marked as unsaved.";
 [a addButtonWithTitle:@"Save"];[a addButtonWithTitle:@"Cancel"];[a addButtonWithTitle:@"Discard"];
 NSInteger choice=[a runModal];return choice==NSAlertThirdButtonReturn||(choice==NSAlertFirstButtonReturn&&[self save:nil]);
}
-(void)loadProject:(NSString*)path{
 if(!canStartImport()||agentSaving||![self canLeave])return;
 [self importProject:path completion:nil];
}
-(void)importProject:(NSString*)path completion:(MediaCompletion)done{
 const auto revision=documentRevision;
 const double sampleRate=rate;
 const CGFloat scale=std::max(1.,mainWindow.backingScaleFactor);
 const auto active=currentFile;
 const CGFloat laneWidth=ruler.laneWidth;
 loadMedia<ProjectOpen>(@"Loading project…",^(ProjectOpen &job){
  if(path&&![path.pathExtension.lowercaseString isEqual:@"json"])job.file=ProjectFile::acquire(path,active);
  job.media.read(path,sampleRate);
  if(job.file)job.file->verify(path);
  engine.stageProject(job.media.staged,job.media.project,&job.media.samples,sampleRate);
  double start=CACurrentMediaTime();
  if(headless)return;
  job.dark=RelayStyle::dark();
  job.pages=initialPages(job.media.project,job.media.staged,sampleRate,scale,laneWidth);
  job.pageMs=(CACurrentMediaTime()-start)*1000;
 },^(ProjectOpen &job){
  double start=CACurrentMediaTime();
  uiStats.mark(@"install",start);
  checkRevision(revision);
  installProject(job.media,revision);
  double installed=CACurrentMediaTime();
  if([path.pathExtension.lowercaseString isEqual:@"json"]){
   markSaved(nil);changed(@"Imported regions");
  }else{
   markSaved(path,job.media.bytes,std::move(job.file));
   activity.stringValue=path?@"":@"New session";
  }
  [self refreshWithPages:(job.dark==RelayStyle::dark()?job.pages:@{}) scale:scale];
  double refreshed=CACurrentMediaTime();
  uiStats.refreshed({job.media.readMs,job.media.decodeMs,job.pageMs,
                     (installed-start)*1000,(refreshed-installed)*1000},refreshed);
 },done);
}
-(void)undoArrangement:(id)sender{
 @try{replayEdit(false);}
 @catch(NSException *e){showIssue(e.reason);NSBeep();}
}
-(void)redoArrangement:(id)sender{
 @try{replayEdit(true);}
 @catch(NSException *e){showIssue(e.reason);NSBeep();}
}
-(void)editRange:(NSMenuItem*)item{performRangeAction(item.representedObject);}
-(void)performEdit:(NSMenuItem*)item{
 auto event=NSApp.currentEvent;
 if(event.type!=NSEventTypeKeyDown||!event.isARepeat)performEditCommand(EditCommand(item.tag));
}
-(void)navigate:(NSMenuItem*)item{
 NSEvent *event=NSApp.currentEvent;
 navigate(Navigation(item.tag),event.type==NSEventTypeKeyDown&&event.isARepeat);
}
-(BOOL)validateMenuItem:(NSMenuItem*)item{
 if(item.action==@selector(navigate:))return validateNavigationItem(item);
 if(item.action==@selector(performEdit:))return validateEditItem(item);
 if(item.action==@selector(toggleAutomation:)){
  item.state=automationMode;
  return !mainWindow.attachedSheet&&![mainWindow.firstResponder isKindOfClass:NSText.class];
 }
 if(item.action==@selector(showDevices:))return engine.current()!=nullptr;
 if(item.action==@selector(editRange:))return validateRangeItem(item);
 if(item.action==@selector(undoArrangement:)||item.action==@selector(redoArrangement:)){
  auto stack=item.action==@selector(undoArrangement:)?history.undo:history.redo;
  return stack.count&&!fileOperationPending()&&![mainWindow.firstResponder isKindOfClass:NSText.class];
 }
 if(isCreateAction(item.action)||(item.action==@selector(promptSendItem:)&&
    [item.representedObject[@"op"] isEqual:@"return-add"]))
  return !mainWindow.attachedSheet&&(!NSApp.keyWindow||NSApp.keyWindow==mainWindow)&&canCreateTrack(item.action);
 if(item.action==@selector(newProject:)||item.action==@selector(openProject:))return canStartImport();
 if(item.action==@selector(save:)||item.action==@selector(saveAs:))return !agentSaving;
 return YES;
}
-(void)newProject:(id)sender{[self loadProject:nil];}
-(void)openProject:(id)sender{
 chooseFile(@"project",^(NSString *path){
  [self loadProject:path];
 });
}
-(BOOL)windowShouldClose:(NSWindow*)sender{[NSApp terminate:nil];return NO;}
-(NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)app{
 if(headless?(dirty||fileOperationPending()):![self canLeave])return NSTerminateCancel;
 if(fileChooser.running)[fileChooser terminate];
 fileChooser=nil;
 // Dispose plug-ins while their runtimes and AppKit are still alive.
 // A static Engine destructor runs after plug-in exit handlers may have run.
 if(!namedSession())disconnectMIDI();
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
// Native responder-chain actions keep Cut, Copy and Paste available in
// text fields and plug-in windows even when the arrangement owns a selection.
static bool clipboardAllowed(SEL action){
 if(!projectKeysAllowed()||rangePreview||fileOperationPending()||isRecording()||editFocus.kind==EditFocus::Note)return false;
 if(action==@selector(selectAll:))return true;
 if(action==@selector(paste:))return insertion&&ArrangementEdit::clipboard.token;
 return rangeSelection||selectedClips.count||editTarget().clip;
}
static void clipboardAction(SEL action){
 if(!clipboardAllowed(action))return;
 @try{
  if(action==@selector(selectAll:))selectAllClips();
  else ArrangementEdit::execute(action==@selector(copy:)?@"copy":action==@selector(cut:)?@"cut":@"paste");
 }@catch(NSException *e){showIssue(e.reason);NSBeep();}
}
// Scope shortcuts to the project window, leaving AU editors and sheets alone.
@interface RelayProjectWindow:NSWindow
@end
@implementation RelayProjectWindow
-(void)copy:(id)sender{clipboardAction(_cmd);}
-(void)cut:(id)sender{clipboardAction(_cmd);}
-(void)paste:(id)sender{clipboardAction(_cmd);}
-(void)selectAll:(id)sender{clipboardAction(_cmd);}
-(BOOL)validateMenuItem:(NSMenuItem *)item{
 auto a=item.action;
 if(a==@selector(copy:)||a==@selector(cut:)||a==@selector(paste:)||a==@selector(selectAll:))return clipboardAllowed(a);
 return [super validateMenuItem:item];
}
// The window can receive Escape before the Edit menu. Reserve the button's
// Panic shortcut for the case where there is no range or loop to dismiss.
-(BOOL)performKeyEquivalent:(NSEvent*)event{
 if((hasSelection()||activeLoop()||rangePreview)&&[event.charactersIgnoringModifiers isEqual:@"\033"]&&
    !(event.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagOption|NSEventModifierFlagControl|NSEventModifierFlagShift))){
  if(self.attachedSheet||[self.firstResponder isKindOfClass:NSText.class])return NO;
  if(!event.isARepeat)performRangeAction(@"clear");
  return YES;
 }
 return [super performKeyEquivalent:event];
}
-(void)sendEvent:(NSEvent*)event{
 if(event.type==NSEventTypeLeftMouseDown||event.type==NSEventTypeRightMouseDown)editFocus={};
 if(event.type==NSEventTypeKeyDown&&(handleSelectionKey(event)||handleEditKey(event)||handleNavigationKey(event)))return;
 if(!motions.empty()&&(event.type==NSEventTypeLeftMouseDown||event.type==NSEventTypeLeftMouseDragged||
                       event.type==NSEventTypeScrollWheel||event.type==NSEventTypeMagnify)){
  auto point=[self.contentView convertPoint:event.locationInWindow fromView:nil];
  if(NSPointInRect(point,scroll.frame)||NSPointInRect(point,ruler.frame)){
   cancelMotion(ruler);
   if(event.type==NSEventTypeLeftMouseDown)
    for(TrackStrip *strip in scroll.rows)cancelMotion(strip);
  }else if(!editorPanel.hidden&&NSPointInRect(point,editorPanel.frame))cancelMotion(editorPanel);
 }
 if(event.type==NSEventTypeKeyDown&&event.charactersIgnoringModifiers.length==1&&
    [event.charactersIgnoringModifiers characterAtIndex:0]==NSF9FunctionKey&&
    !(event.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))&&
    !self.attachedSheet&&![self.firstResponder isKindOfClass:NSText.class]){
  if(!event.isARepeat)[studio toggleRecord:nil];
  return;
 }
 if(event.type==NSEventTypeKeyDown&&[event.charactersIgnoringModifiers.lowercaseString isEqual:@"a"]&&
    !(event.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))&&
    !self.attachedSheet&&![self.firstResponder isKindOfClass:NSText.class]){
  if(!event.isARepeat)[studio toggleAutomation:nil];
  return;
 }
 if(event.type==NSEventTypeKeyDown &&
    [event.charactersIgnoringModifiers isEqualToString:@" "] &&
    !(event.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagOption|
                             NSEventModifierFlagControl|NSEventModifierFlagFunction)) &&
    !self.attachedSheet && ![self.firstResponder isKindOfClass:NSText.class]){
  if(event.modifierFlags&NSEventModifierFlagShift){
   if(!event.isARepeat&&engine.transport.mode()==Transport::Mode::Paused)
    requestTransport(RelayKey::Play,PlayFrom::Cursor);
  }else if(!event.isARepeat)requestTransport(engine.transport.running()?RelayKey::Pause:RelayKey::Play);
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
    uiStats.scan=elapsed*1000;
    [menu addItemsWithTitles:names];
    if([menu itemWithTitle:@"Serum2"])[menu selectItemWithTitle:@"Serum2"];
    updateDeviceControls();
   });
  }
 });
}
@implementation Studio (Presentation)
-(void)windowDidResize:(NSNotification*)note{
 if(note.object!=mainWindow||!scroll)return;
 // The top controls keep their natural size. Shrink the picker before
 // sacrificing the visible editing area on compact screens.
 NSSize size=mainWindow.contentView.bounds.size;
 [tools setFrameSize:NSMakeSize(std::min(size.width,double(Layout::width))-Layout::zoomTools,42)];
 CGFloat masterWidth=std::min(268.,size.width-850);
 masterLabel.frame=NSMakeRect(size.width-masterWidth-20,24,masterWidth,20);
 masterMeter.frame=NSMakeRect(NSMinX(masterLabel.frame)+58,26,masterWidth-58,12);
 [scroll sizeDocument];
 for(TrackStrip *strip in scroll.rows)[strip.wave syncRange];
 [ruler showTick:displayedFrame()/BeatClock{rate,double(engine.transport.bpm())}.framesPerTick() force:NO];
}

-(void)buildWindow{
 using namespace Layout;
 CGFloat height=std::clamp(NSScreen.mainScreen.visibleFrame.size.height-38,640.,764.);
 mainWindow=[[RelayProjectWindow alloc]initWithContentRect:NSMakeRect(0,0,width,height) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
 mainWindow.contentMinSize=NSMakeSize(minWidth,minHeight);
 mainWindow.title=namedSession()?[@"Relay — " stringByAppendingString:sessionName]:@"Relay";mainWindow.delegate=studio;mainWindow.releasedWhenClosed=NO;
 id preference=[NSUserDefaults.standardUserDefaults objectForKey:@"RelayDark"];
 bool dark=preference?[preference boolValue]:[[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
 RelayStyle::setDark(dark);
 mainWindow.appearance=[NSAppearance appearanceNamed:dark?NSAppearanceNameDarkAqua:NSAppearanceNameAqua];
 Canvas *v=panel(nil,NSMakeRect(0,0,width,height),casework);mainWindow.contentView=v;
 v.layer.cornerRadius=0;
 header=[[TransportPanel alloc]initWithFrame:NSMakeRect(0,0,width,64)];[v addSubview:header];
 label(header,@"Relay",NSMakeRect(47,19,69,28),19,graphite).font=RelayStyle::plex(19,true);
 titleLabel=label(header,@"",NSMakeRect(123,23,254,22),13,graphite);titleLabel.font=RelayStyle::plex(13);
 issueLabel=label(header,@"",NSMakeRect(123,23,254,22),12,graphite);issueLabel.hidden=YES;
 clockLabel=[[TransportClock alloc]initWithFrame:NSMakeRect(548,12,128,40)];
 clockLabel.position=@"001.1.000";[header addSubview:clockLabel];
 constexpr RelayKey roles[]={RelayKey::Play,RelayKey::Pause,RelayKey::Stop};
 for(int i=0;i<3;i++){
  auto b=keyFace(header,roles[i],(@[@"Play",@"Pause",@"Stop"])[i],NSMakeRect(i==2?432:385,13.5,37,37),@selector(loops:));
  b.toolTip=b.title;
 }
 buildRecordingUI();
 loopKey=keyFace(header,RelayKey::Mode,@"Loop",NSMakeRect(713,19,46,26),@selector(toggleLoop:));
 loopKey.toolTip=@"Toggle arrangement loop · ⌘L sets the brace to a time selection";
 loopKey.accessibilityLabel=@"Arrangement loop";
 refreshBrace();
 speed=label(header,@"",NSMakeRect(766,24,64,22),13,graphite);
 masterLabel=label(header,@"Master",NSMakeRect(830,24,210,20),12,graphite);
 masterLabel.alignment=NSTextAlignmentLeft;
 masterMeter=[[Monitor alloc]initWithFrame:NSMakeRect(888,26,152,12)];
 masterMeter.wantsLayer=YES;masterMeter.toolTip=@"Stereo master peak before clipping";
 [header addSubview:masterMeter];
 header.autoresizingMask=NSViewWidthSizable;
 tools=[[Canvas alloc]initWithFrame:NSMakeRect(0,64,width-Layout::zoomTools,42)];[v addSubview:tools];
 picker=[[SelectorKey alloc]initWithFrame:NSMakeRect(12,7,160,29) pullsDown:NO];
 [tools addSubview:picker];
 instrumentButton=cap(tools,@"+ Instrument",NSMakeRect(175,5,104,31),@selector(addInstrument:));
 if(desktop)discoverInstruments(picker);
 sampleButton=cap(tools,@"+ Sample…",NSMakeRect(281,5,96,31),@selector(addSample:));
 cap(tools,@"Remove",NSMakeRect(379,5,73,31),@selector(removeTrack:));
 samplerTab=keyFace(tools,RelayKey::Mode,@"Sampler",NSMakeRect(462,8,74,25),@selector(sequence:));
 editorSwitch=keyFace(tools,RelayKey::Mode,@"Sequencer",NSMakeRect(538,8,85,25),@selector(sequence:));
 devicesTab=keyFace(tools,RelayKey::Mode,@"FX",NSMakeRect(625,8,39,25),@selector(sequence:));
 devicesTab.toolTip=@"Devices · ⌘⇧D";devicesTab.accessibilityLabel=@"Devices";
 cap(tools,@"Panic",NSMakeRect(670,5,59,31),@selector(panic:)).keyEquivalent=@"\033";
 themeKey=cap(tools,dark?@"☀":@"☾",NSMakeRect(730,5,36,31),@selector(toggleTheme:));
 themeKey.accessibilityLabel=@"Toggle light and dark appearance";
 closeEditor=cap(tools,@"Hide editor",NSMakeRect(767,5,94,31),@selector(closeEditorPanel:));
 automationKey=keyFace(tools,RelayKey::Mode,@"A",NSMakeRect(861,8,26,25),@selector(toggleAutomation:));
 automationKey.toolTip=@"Automation mode · A";automationKey.accessibilityLabel=@"Automation mode";
 for(NSView *key in tools.subviews)
  key.autoresizingMask=key==picker?NSViewWidthSizable:NSViewMinXMargin;
 followKey=keyFace(v,RelayKey::Mode,@"Follow",NSMakeRect(890,72,58,25),@selector(followTimeline:));
 followKey.autoresizingMask=NSViewMinXMargin;
 ruler=[[Ruler alloc]initWithFrame:NSMakeRect(0,top-25,width,24)];[v addSubview:ruler];
 ruler.autoresizingMask=NSViewWidthSizable;
 nextSends=keyFace(ruler,RelayKey::Action,@"›",NSMakeRect(193,2,18,20),@selector(pageSends:));
 nextSends.toolTip=@"Next pair of send destinations";nextSends.accessibilityLabel=nextSends.toolTip;
 ruler.toolTip=@"Drag the top edge to set, move or resize the loop · Command bypasses snap · Click below to seek or drag to pan and zoom";
 for(int i=0;i<3;i++){
  auto key=cap(v,(@[@"−",@"Fit",@"+"])[i],NSMakeRect(953+29*i+(i==2?8:0),69,i==1?37:29,31),@selector(zoomControl:),i-1);
  key.target=ruler;key.autoresizingMask=NSViewMinXMargin;
  key.toolTip=(@[@"Zoom out",@"Fit entire arrangement",@"Zoom in"])[i];
  key.accessibilityLabel=key.toolTip;
 }
 scroll=[[TrackList alloc]initWithFrame:NSMakeRect(0,top,width,height-top-editorHeight)];
 scroll.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
 scroll.hasHorizontalScroller=NO;
 scroll.horizontalScrollElasticity=NSScrollElasticityNone;
 scroll.verticalScrollElasticity=NSScrollElasticityNone;
 scroll.drawsBackground=NO;scroll.hasVerticalScroller=NO;[v addSubview:scroll];
 editorPanel=[[SliceEditor alloc]initWithFrame:NSMakeRect(0,height-editorHeight,width,editorHeight)];
 editorPanel.wantsLayer=YES;editorPanel.layer.backgroundColor=ink(paper).CGColor;
 roll=[[PianoRoll alloc]initWithFrame:editorPanel.frame];
 [v addSubview:roll];
 devicePanel=[[DeviceInspector alloc]initWithFrame:editorPanel.frame];[v addSubview:devicePanel];
 [editorPanel prepareControls];
 [v addSubview:editorPanel];
 for(NSView *editor in @[editorPanel,roll,devicePanel])
  editor.autoresizingMask=NSViewWidthSizable|NSViewMinYMargin;
 diagnostics=[Diagnostics new];
 midiLight=[[MidiIndicator alloc]initWithFrame:NSMakeRect(679,16,32,32)];
 midiLight.bordered=NO;midiLight.title=@"";
 midiLight.toolTip=@"MIDI input · Click for diagnostics";
 midiLight.accessibilityLabel=@"MIDI input and diagnostics";
 midiLight.target=self;midiLight.action=@selector(showDiagnostics:);
 [header addSubview:midiLight];
 [studio refresh];
 startDisplayLink(ruler,self,@selector(display:));
}
-(void)display:(id)sender{
 double now=CACurrentMediaTime();
 bool visible=mainWindow.occlusionState&NSWindowOcclusionStateVisible;
 uiStats.display(now,visible);
 if(visible)[self presentFrame:displayedFrame() atTime:now];
 else if(!motions.empty())advanceMotions(now,displayedFrame());
}
// Every visible cursor sees the same transport sample, including at a wrap.
-(void)presentFrame:(double)frame atTime:(double)now{
  if(!motions.empty())advanceMotions(now,frame);
  BeatClock clock{rate,double(engine.transport.bpm())};
  double tick=frame/clock.framesPerTick();
  [ruler showTick:tick force:NO];
  if(!roll.hidden)[roll showTick:tick atTime:now];
  if(!editorPanel.hidden)[editorPanel showFrame:frame];

  [midiLight tick:now];
  [diagnostics tick:now];
  if(issueUntil&&now>=issueUntil){
   issueUntil=0;issueLabel.hidden=YES;titleLabel.hidden=NO;
  }
  // Text and meters need fewer redraws than cursors.
  if(now<nextMeterUpdate)return;
  nextMeterUpdate=now+.06;
  pollAudioInput();
  refreshStreamDetail();
  if(isRecording())[recordPanel updateCount];
  if(!editorPanel.hidden)[editorPanel tick];
  auto pos=clock.position(uint64_t(frame));
  if(!roll.hidden)[roll showPosition:pos];
  NSString *position=[NSString stringWithFormat:@"%03llu.%u.%03u",pos.bar,pos.beat,pos.tick];
  if(![position isEqual:clockLabel.position]){
   clockLabel.position=position;clockLabel.needsDisplay=YES;
  }
  updateLabel(speed,[NSString stringWithFormat:@"%u BPM",engine.transport.bpm()]);
  NSString *audioMessage=nil;
  if(startingDevices)audioMessage=@"Connecting audio…";
  else if(engine.audio.restartError)audioMessage=@"Audio offline · Play to retry";
  else if(!output)audioMessage=@"Audio unavailable · Reopen Relay";
  NSRect visible=scroll.documentVisibleRect;
  for(TrackStrip *strip in scroll.rows)
   if(NSIntersectsRect(strip.frame,visible))[strip.meter tick];
  if(engine.audio.available()){
   for(unsigned i=0;i<engine.voices.size();i++){
    int error=engine.voices[i]->error.load();
    if(error)audioMessage=[NSString stringWithFormat:@"Track %d render error %d",i+1,error];
   }
  }
  updateLabel(masterLabel,audioMessage?:@"Master");
  masterMeter.hidden=audioMessage!=nil;
  [masterMeter consume:engine.masterMeters];
}
@end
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
   NSString *failure=nil;
   @try{
    require(bool(*startup),@"Audio engine is busy");
    prepareAudio(unit,sampleRate);
    double begin=CACurrentMediaTime();
    check(AudioOutputUnitStart(unit),@"Start audio");
    outputMs=(CACurrentMediaTime()-begin)*1000;
   }@catch(NSException *e){
    if(unit)AudioComponentInstanceDispose(unit);
    unit=nullptr;failure=e.reason;
   }
   double elapsed=CACurrentMediaTime()-start;
   dispatch_async(dispatch_get_main_queue(),^{
    uiStats.devices=elapsed*1000;
    uiStats.startOutput=outputMs;
    if(unit){setDeviceRate(sampleRate);output=unit;if(!namedSession())connectMIDI();}
    else activity.stringValue=failure?:@"Audio unavailable";
    (*startup).release();
    uiStats.mark(@"devices ready",CACurrentMediaTime());
    startingDevices=false;
    updateDeviceControls();
   });
  }
 });
}
static NSMenu *projectMenu(Studio *target){
 NSMenu *file=[[NSMenu alloc]initWithTitle:@"File"];
 [file addItemWithTitle:@"New" action:@selector(newProject:) keyEquivalent:@"n"];
 [file addItemWithTitle:@"Open…" action:@selector(openProject:) keyEquivalent:@"o"];
 [file addItem:NSMenuItem.separatorItem];
 [file addItemWithTitle:@"Save" action:@selector(save:) keyEquivalent:@"s"];
 auto saveAs=[file addItemWithTitle:@"Save As…" action:@selector(saveAs:) keyEquivalent:@"s"];
 saveAs.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
 for(NSMenuItem *item in file.itemArray)if(!item.isSeparatorItem)item.target=target;
 return file;
}
static int desktopMain(){
 uiStats.launch(CACurrentMediaTime());
 [NSApplication sharedApplication];[NSApp setActivationPolicy:headless?NSApplicationActivationPolicyProhibited:NSApplicationActivationPolicyRegular];
 desktop=true;umask(0077);
 NSString *base=NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
 if(namedSession()){
  // The CLI starts the checkout binary with the repository as cwd.
  base=NSFileManager.defaultManager.currentDirectoryPath;
  if(!headless){
   int guard=open([base stringByAppendingPathComponent:@"build/instances.lock"].fileSystemRepresentation,O_CREAT|O_RDWR|O_CLOEXEC,0600);
   require(guard>=0&&!flock(guard,LOCK_SH|LOCK_NB),@"Session app is being updated");
  }
  root=[[base stringByAppendingPathComponent:@".local/sessions"] stringByAppendingPathComponent:sessionName];
  require([root.stringByResolvingSymlinksInPath isEqual:[base.stringByResolvingSymlinksInPath stringByAppendingPathComponent:
          [@".local/sessions" stringByAppendingPathComponent:sessionName]]],@"Session directory cannot be a symlink");
 }else root=[base stringByAppendingPathComponent:@".local/session"];
 [[NSFileManager defaultManager]createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
 int fd=open(local(@"host.lock").fileSystemRepresentation,O_CREAT|O_RDWR|O_CLOEXEC,0600);
 if(fd<0||flock(fd,LOCK_EX|LOCK_NB)){if(namedSession())return 1;alert(@"Relay is already running or the session is unavailable.");return 1;}
 [[NSFileManager defaultManager]removeItemAtPath:local(@"request.json") error:nil];
 require([json(instanceInfo()) writeToFile:local(@"instance.json") atomically:YES],@"Cannot publish instance");
 engine.project=[RelayProject new];studio=[Studio new];NSApp.delegate=studio;
 if(headless){
  setDeviceRate(rate);
  serve(externalCommand);
  [NSApp run];return 0;
 }
 NSMenu *menu=[NSMenu new];NSMenuItem *item=[menu addItemWithTitle:@"Relay" action:NULL keyEquivalent:@""];
 item.submenu=[NSMenu new];[item.submenu addItemWithTitle:@"Quit Relay" action:@selector(terminate:) keyEquivalent:@"q"];
 [menu addItemWithTitle:@"File" action:NULL keyEquivalent:@""].submenu=projectMenu(studio);
 NSMenuItem *edit=[menu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""];
 edit.submenu=[[NSMenu alloc]initWithTitle:@"Edit"];
 [edit.submenu addItemWithTitle:@"Undo Project Edit" action:@selector(undoArrangement:) keyEquivalent:@"z"].target=studio;
 auto redo=[edit.submenu addItemWithTitle:@"Redo Project Edit" action:@selector(redoArrangement:) keyEquivalent:@"z"];
 redo.target=studio;redo.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
 [edit.submenu addItem:NSMenuItem.separatorItem];
 addEditItems(edit.submenu);
 addRangeItems(edit.submenu);
 [edit.submenu addItem:NSMenuItem.separatorItem];
 [edit.submenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
 [edit.submenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
 [edit.submenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
 [edit.submenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
 [menu addItemWithTitle:@"Create" action:NULL keyEquivalent:@""].submenu=createMenu();
 NSMenu *view=[[NSMenu alloc]initWithTitle:@"View"];
 [menu addItemWithTitle:@"View" action:NULL keyEquivalent:@""].submenu=view;
 addNavigationItems(view);
 [view addItemWithTitle:@"Automation Mode" action:@selector(toggleAutomation:) keyEquivalent:@""].target=studio;
 auto devices=[view addItemWithTitle:@"Devices" action:@selector(showDevices:) keyEquivalent:@"d"];
 devices.target=studio;devices.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift;
 [view addItemWithTitle:@"Diagnostics" action:@selector(showDiagnostics:) keyEquivalent:@"i"].target=studio;
 NSApp.mainMenu=menu;
 startDevices();
 double start=CACurrentMediaTime();
 [studio buildWindow];updateDeviceControls();
 [mainWindow center];[mainWindow makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
 uiStats.window=(CACurrentMediaTime()-start)*1000;
 [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:^(NSTimer *timer){refreshLatencyPlans();}];
 serve(externalCommand);[NSApp run];return 0;
}
