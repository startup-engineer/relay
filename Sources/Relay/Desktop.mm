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
static NSButton *button(NSView *v,NSString *text,NSRect r,SEL action,int tag=-1){
 NSButton *b=[NSButton buttonWithTitle:text target:NSApp.delegate action:action];
 b.frame=r;b.tag=tag;[v addSubview:b];return b;
}
static constexpr unsigned mint=0x76e6bb,white=0xf4f5f8,dim=0xa4afbc,bg=0x15171d;
static NSTextField *activity,*master,*titleLabel;
static NSWindow *mainWindow;
static NSPopUpButton *picker;
static NSScrollView *scroll;
static NSString *currentPath;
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
#include "SampleLoader.mm"
#include "StereoPath.mm"
#include "Monitor.mm"
#include "Playhead.mm"
#include "SliceEditor.mm"
#include "PianoRoll.mm"
@interface Studio:NSObject<NSApplicationDelegate,NSWindowDelegate>
-(void)refresh;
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
  engine.setBpm([q[@"bpm"] unsignedIntValue]);changed(@"Agent   /   Tempo updated");[roll bind];
  return desktopCommand(@{@"op":@"status"});
 }
 if([op isEqual:@"play"]||[op isEqual:@"pause"]||[op isEqual:@"stop"]){
  if([op isEqual:@"play"])engine.transport.play();
  else if([op isEqual:@"pause"])engine.transport.pause();
  else engine.transport.stop();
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
  auto p=BeatClock{rate,double(engine.transport.bpm())}.position(engine.transport.position());
  NSDictionary *render=@{@"loadPercent":@(renderStats.loadPermille.load()/10.),
   @"peakPercent":@(renderStats.peakPermille.load()/10.),@"bufferFrames":@(renderStats.blockSize.load()),
   @"overruns":@(renderStats.overruns.load()),@"errors":@(renderStats.failures.load())};
  return @{@"loadingSamples":@(loadingSamples),@"render":render,@"rollRefreshHz":@(roll.refreshHz),@"bpm":@(engine.transport.bpm()),@"bar":@(p.bar),@"beat":@(p.beat),@"tick":@(p.tick),@"sampler":sampler,@"running":@(engine.transport.running()),@"transportFrame":@(engine.transport.position()),@"midiOn":@(box?box->on.load():0),@"midiOff":@(box?box->off.load():0),
   @"midiDrops":@(input.drops.load()),@"held":@(input.held.load()),@"unmatched":@(input.unmatched.load()),@"resets":@(input.resets.load()),@"midiErrors":@(box?box->failures.load():0),@"peak":@(engine.masterPeak.load()),@"tracks":rows,@"selected":engine.project.selected,@"plugin":au&&au->plugin?au->plugin:@"",@"parameters":@(au?au->params.count:0),@"audio":@(output!=nullptr),@"rate":@(rate),@"frames":@(frames.load()),@"midiSources":@(sources),@"pid":@(getpid()),@"dirty":@(dirty)};
 }
 if([op isEqual:@"select"]){
  require([[engine.project.tracks valueForKey:@"id"] containsObject:q[@"track"]],@"Unknown track");
  engine.project.selected=q[@"track"];engine.focusTrack();[studio refresh];return desktopCommand(@{@"op":@"status"});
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
@implementation Studio
-(void)sequence:(id)sender{showRoll();}
-(void)panic:(id)sender{stopNotes();}
-(void)refresh{
 titleLabel.stringValue=currentPath?currentPath.lastPathComponent.stringByDeletingPathExtension:@"Untitled session";
 [editorPanel bindSelection];[roll bind];
 CGFloat available=editorPanel.hidden?458:190;
 scroll.frame=NSMakeRect(28,184,904,available);
 Canvas *list=[[Canvas alloc]initWithFrame:NSMakeRect(0,0,904,std::max(available,engine.project.tracks.count*88.))];
 if(!engine.project.tracks.count){
  label(list,@"Start with a sound",NSMakeRect(30,86,500,36),24,white);
  label(list,@"Choose an instrument above or load a sample from your Mac.",NSMakeRect(30,132,680,25),14,dim);
  label(list,@"Select a track to route your MIDI keyboard to it.",NSMakeRect(30,160,680,25),14,dim);
 }
 for(unsigned i=0;i<engine.published;i++){
  auto t=engine.project.tracks[i];auto &v=*engine.voices[i];BOOL active=engine.selected()==i;
  auto row=panel(list,NSMakeRect(0,i*88,894,80),active?0x283b3b:0x22262e);
  label(row,[NSString stringWithFormat:@"%02d",i+1],NSMakeRect(14,28,34,24),16,active?mint:dim);
  label(row,t[@"name"],NSMakeRect(52,13,199,24),16,white);
  label(row,v.instrument.unit?@"AU INSTRUMENT":@"SAMPLER",NSMakeRect(52,45,150,19),11,active?mint:dim);
  button(row,active?@"Selected":@"Select",NSMakeRect(238,10,94,31),@selector(selectRow:),i);
  button(row,v.instrument.unit?@"Editor":v.playing?@"Loop on":@"Loop off",NSMakeRect(238,41,94,31),@selector(play:),i);
  if(!v.instrument.unit){
   Monitor *wave=[[Monitor alloc]initWithFrame:NSMakeRect(346,14,164,50)];wave.index=i;
   wave.waveform=waveformPath(v,NSMakeRect(0,3,162,44),54,1);
   [row addSubview:wave];
  }else label(row,active?@"MIDI input active":@"Select for MIDI",NSMakeRect(350,30,160,25),13,dim);
  for(int j=0;j<2;j++){
   NSString *key=j?@"pan":@"gain";
   label(row,j?@"PAN":@"LEVEL",NSMakeRect(528,16+j*31,48,19),10,dim);
   NSSlider *s=[NSSlider sliderWithValue:[t[key] doubleValue] minValue:j?-1:0 maxValue:1 target:self action:@selector(slide:)];
   s.frame=NSMakeRect(576,10+j*31,133,26);s.tag=2*i+j;s.continuous=YES;[row addSubview:s];
   NSString *flag=j?@"solo":@"mute";
   NSButton *b=[NSButton checkboxWithTitle:j?@"Solo":@"Mute" target:self action:@selector(toggle:)];
   b.frame=NSMakeRect(722,13+j*31,68,22);b.tag=2*i+j;b.state=[t[flag] boolValue];[row addSubview:b];
  }
  Monitor *m=[[Monitor alloc]initWithFrame:NSMakeRect(800,34,76,10)];m.index=i;[row addSubview:m];
 }
 scroll.documentView=list;
 if(engine.selected()!=NSNotFound)[list scrollRectToVisible:NSMakeRect(0,engine.selected()*88,880,80)];
}
-(void)selectRow:(NSButton*)b{engine.project.selected=engine.project.tracks[b.tag][@"id"];engine.focusTrack();[self refresh];}
-(void)play:(NSButton*)b{
 auto &v=*engine.voices[b.tag];
 if(v.instrument.unit){
  [self selectRow:b];
  @try{if(!v.window)v.window=v.instrument.editor();else [v.window makeKeyAndOrderFront:nil];}
  @catch(NSException *e){alert(e.reason);}
 }else{v.playing=!v.playing;if(v.playing)engine.transport.play();changed(v.playing?@"Full loop enabled":@"Full loop disabled   /   Keyboard chops remain active");[self refresh];}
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
-(void)loops:(NSButton*)b{
 if(b.tag==1)engine.transport.play();
 else if(b.tag==0)engine.transport.pause();
 else engine.transport.stop();
 [self refresh];
}
-(void)slide:(NSSlider*)s{
 auto t=engine.project.tracks[s.tag/2];t[s.tag%2?@"pan":@"gain"]=@(s.doubleValue);
 engine.syncMix(*engine.voices[s.tag/2],t);changed([NSString stringWithFormat:@"%@    /    %@  %.2f",t[@"name"],s.tag%2?@"Pan":@"Level",s.doubleValue]);
}
-(void)toggle:(NSButton*)b{
 auto t=engine.project.tracks[b.tag/2];t[b.tag%2?@"solo":@"mute"]=@(b.state==NSControlStateValueOn);
 engine.syncMix(*engine.voices[b.tag/2],t);changed(@"Updated mix");
}
-(void)add:(NSButton*)b{
 NSString *source=picker.titleOfSelectedItem;
 if(b.tag==1){
  NSOpenPanel *p=[NSOpenPanel openPanel];p.allowedContentTypes=@[UTTypeWAV,UTTypeAIFF,[UTType typeWithFilenameExtension:@"caf"]];
  if([p runModal]!=NSModalResponseOK)return;
  NSString *path=p.URL.path;
  prepareSamples(@[@{@"kind":@"sample",@"source":path}],^(SampleBatch &samples){
   engine.addTrack(path,@"sample",&samples[0]);
   changed([@"Added   /   " stringByAppendingString:path.lastPathComponent]);[self refresh];
  });
  return;
 }
 if(!source)return;
 @try{engine.addTrack(source,@"instrument");changed([@"Added   /   " stringByAppendingString:source.lastPathComponent]);[self refresh];}
 @catch(NSException *e){alert(e.reason);}
}
-(BOOL)write:(NSString*)path{
 @try{
  engine.saveProject(path);++documentRevision;currentPath=path;dirty=NO;mainWindow.documentEdited=NO;
  activity.stringValue=[@"Saved   /   " stringByAppendingString:path];[self refresh];return YES;
 }@catch(NSException *e){alert(e.reason);return NO;}
}
-(BOOL)saveAs:(id)sender{
 NSSavePanel *p=[NSSavePanel savePanel];p.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"relayproject"]];
 p.nameFieldStringValue=@"Session.relayproject";
 return [p runModal]==NSModalResponseOK&&[self write:p.URL.path];
}
-(BOOL)save:(id)sender{return currentPath?[self write:currentPath]:[self saveAs:sender];}
-(BOOL)canLeave{
 if(!dirty&&!engine.project.tracks.count)return YES;
 NSAlert *a=[NSAlert new];a.messageText=@"Save this session before leaving?";
 a.informativeText=@"Instrument editor changes may not be marked as unsaved.";
 [a addButtonWithTitle:@"Save"];[a addButtonWithTitle:@"Cancel"];[a addButtonWithTitle:@"Discard"];
 NSInteger choice=[a runModal];return choice==NSAlertThirdButtonReturn||(choice==NSAlertFirstButtonReturn&&[self save:nil]);
}
-(void)openProject:(NSButton*)sender{
 if(loadingSamples){alert(@"Finish loading samples before changing projects.");return;}
 NSString *path=nil;
 if(sender.tag!=1){
  NSOpenPanel *p=[NSOpenPanel openPanel];p.allowedContentTypes=@[[UTType typeWithFilenameExtension:@"relayproject"]];
  if([p runModal]!=NSModalResponseOK)return;
  path=p.URL.path;
 }
 if(![self canLeave])return;
 RelayProject *next=path?[RelayProject read:[NSDictionary dictionaryWithContentsOfFile:path]]:[RelayProject new];
 if(!next){alert(@"Invalid project");return;}
 const auto revision=documentRevision;
 prepareSamples(next.tracks,^(SampleBatch &samples){
  installProject(next,samples,revision);
  currentPath=path;dirty=NO;mainWindow.documentEdited=NO;
  activity.stringValue=path?:@"New session";[self refresh];
 });
}
-(BOOL)windowShouldClose:(NSWindow*)sender{[NSApp terminate:nil];return NO;}
-(NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)app{
 if(![self canLeave])return NSTerminateCancel;
 if(output)AudioOutputUnitStop(output);
 if(midi)MIDIClientDispose(midi);
 return NSTerminateNow;
}
@end
static void buildWindow(){
 mainWindow=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,960,712) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
 mainWindow.title=@"Relay";mainWindow.delegate=studio;mainWindow.releasedWhenClosed=NO;
 mainWindow.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
 Canvas *v=panel(nil,NSMakeRect(0,0,960,712),bg);mainWindow.contentView=v;
 label(v,@"R E L A Y",NSMakeRect(28,24,115,24),16,mint);
 titleLabel=label(v,@"",NSMakeRect(150,18,274,38),24,white);
 button(v,@"Sequencer",NSMakeRect(432,19,134,32),@selector(sequence:));
 button(v,@"New",NSMakeRect(569,19,80,32),@selector(openProject:),1);
 button(v,@"Open…",NSMakeRect(649,19,85,32),@selector(openProject:));
 button(v,@"Save",NSMakeRect(739,19,82,32),@selector(save:)).keyEquivalent=@"s";
 button(v,@"Save As…",NSMakeRect(821,19,112,32),@selector(saveAs:));
 Canvas *bar=panel(v,NSMakeRect(28,76,904,62),0x232731);
 picker=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(12,15,196,32) pullsDown:NO];
 NSString *dir=@"/Library/Audio/Plug-Ins/Components";
 for(NSString *file in [[[NSFileManager defaultManager]contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]){
  if(![file.pathExtension isEqual:@"component"])continue;
  NSDictionary *meta=[[NSBundle bundleWithPath:[dir stringByAppendingPathComponent:file]].infoDictionary[@"AudioComponents"] firstObject];
  if([meta[@"type"] isEqual:@"aumu"])[picker addItemWithTitle:file.stringByDeletingPathExtension];
 }
 if([picker itemWithTitle:@"Serum2"])[picker selectItemWithTitle:@"Serum2"];
 [bar addSubview:picker];
 button(bar,@"+ Instrument",NSMakeRect(209,15,130,32),@selector(add:),0);
 button(bar,@"+ Sample…",NSMakeRect(345,15,129,32),@selector(add:),1);
 button(bar,@"Remove selected",NSMakeRect(481,15,154,32),@selector(removeTrack:));
 button(bar,@"Play",NSMakeRect(648,15,76,32),@selector(loops:),1);
 button(bar,@"Pause",NSMakeRect(724,15,88,32),@selector(loops:),0);
 button(bar,@"Stop",NSMakeRect(812,15,80,32),@selector(loops:),2);
 NSTextField *clockLabel=label(v,@"",NSMakeRect(407,160,130,20),12,white);
 label(v,@"TRACKS",NSMakeRect(30,160,75,19),12,dim);
 button(v,@"Panic",NSMakeRect(105,152,86,30),@selector(panic:)).keyEquivalent=@"\033";
 NSTextField *counts=label(v,@"",NSMakeRect(205,160,197,19),12,dim);
 master=label(v,@"",NSMakeRect(541,160,390,20),12,mint);master.alignment=NSTextAlignmentRight;
 scroll=[[NSScrollView alloc]initWithFrame:NSMakeRect(28,190,904,334)];
 scroll.drawsBackground=NO;scroll.hasVerticalScroller=YES;[v addSubview:scroll];
 editorPanel=[[SliceEditor alloc]initWithFrame:NSMakeRect(28,387,904,254)];
 editorPanel.wantsLayer=YES;editorPanel.layer.backgroundColor=ink(0x22262e).CGColor;
 editorPanel.layer.cornerRadius=9;[v addSubview:editorPanel];
 animateEditor(editorPanel,@selector(updateCursor:));
 label(v,@"ACTIVITY",NSMakeRect(30,672,84,22),11,mint);
 activity=label(v,@"Session ready",NSMakeRect(122,668,555,26),14,white);
 NSTextField *load=label(v,@"",NSMakeRect(681,671,250,22),12,mint);
 load.alignment=NSTextAlignmentRight;
 load.toolTip=@"Average render time as a fraction of buffer duration. Overruns since launch.";
 [studio refresh];[mainWindow center];[mainWindow makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];
 [NSTimer scheduledTimerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *timer){
  if(rollWindow.occlusionState&NSWindowOcclusionStateVisible)[roll tick];
  if(!(mainWindow.occlusionState&NSWindowOcclusionStateVisible))return;
  auto overruns=renderStats.overruns.load();
  updateLabel(load,[NSString stringWithFormat:@"DSP  %.1f%%     /     %llu overruns",renderStats.loadPermille.load()/10.,overruns]);
  if(overruns&&![load.textColor isEqual:ink(0xffca78)])load.textColor=ink(0xffca78);
  [editorPanel tick];
  auto box=input.selected.load()?&engine.current()->port:nullptr;
  double seconds=engine.transport.position()/rate;
  updateLabel(clockLabel,[NSString stringWithFormat:@"%@  %02d:%05.2f",engine.transport.running()?@"▶":@"Ⅱ",int(seconds/60),fmod(seconds,60)]);
  updateLabel(counts,box?[NSString stringWithFormat:@"MIDI   %u on   /   %u off",box->on.load(),box->off.load()]:@"No MIDI target");
  updateLabel(master,output?[NSString stringWithFormat:@"%.0f Hz     /     %d MIDI sources     /     MASTER   %.1f dBFS",rate,sources,20*log10(std::max(.00001f,engine.masterPeak.load()))]:@"Audio unavailable   /   Reopen Relay to retry");
  NSRect visible=scroll.documentVisibleRect;
  for(NSView *row in [scroll.documentView subviews]){
   if(!NSIntersectsRect(row.frame,visible))continue;
   for(NSView *m in row.subviews)if([m isKindOfClass:Monitor.class])[(Monitor*)m tick];
  }
  for(unsigned i=0;i<engine.published;i++)if(engine.voices[i]->error.load())master.stringValue=[NSString stringWithFormat:@"Track %d render error %d",i+1,engine.voices[i]->error.load()];
 }];
}
static int desktopMain(){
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
 buildWindow();
 @try{connectAudio();check(AudioOutputUnitStart(output),@"Play");connectMIDI();}
 @catch(NSException *e){if(output)AudioComponentInstanceDispose(output);output=nullptr;activity.stringValue=e.reason;}
 serve(desktopCommand);[NSApp run];return 0;
}
