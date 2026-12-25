// Coalesce Core MIDI input between display frames. Sequencer and preview
// events bypass this indicator, even when they target the selected track.
@interface MidiIndicator:NSButton {
 double litUntil;
}
@property(readonly) BOOL lit;
-(void)tick:(double)now;
@end
@implementation MidiIndicator
-(void)tick:(double)now{
 if(midiActivity.load(std::memory_order_relaxed)&&midiActivity.exchange(false,std::memory_order_relaxed))
  litUntil=now+.11;
 BOOL next=now<litUntil;
 if(_lit!=next){_lit=next;self.needsDisplay=YES;}
}
-(void)drawRect:(NSRect)dirty{
 [ink(_lit?RelayStyle::Accent:RelayStyle::Rail)setFill];
 NSRectFill(NSMakeRect(NSMidX(self.bounds)-4,NSMidY(self.bounds)-4,8,8));
}
@end

@interface Diagnostics:NSPopover {
 NSTextField *dsp,*device,*overruns,*midi,*notes,*external;
 double nextUpdate;
}
-(void)refreshStats;
-(void)tick:(double)now;
@end
@implementation Diagnostics
-(instancetype)init{
 if(!(self=[super init]))return nil;
 self.behavior=NSPopoverBehaviorTransient;
 auto view=[[Canvas alloc]initWithFrame:NSMakeRect(0,0,318,269)];
 auto controller=[NSViewController new];
 controller.view=view;self.contentViewController=controller;
 label(view,@"Diagnostics",NSMakeRect(18,15,280,22),15,Layout::graphite).font=RelayStyle::plex(15,true);
 auto row=[&](NSString *name,CGFloat y){
  label(view,name,NSMakeRect(18,y,108,20),12,Layout::muted);
  auto value=label(view,@"",NSMakeRect(126,y,174,20),12,Layout::graphite);
  value.font=RelayStyle::plex(12);value.alignment=NSTextAlignmentRight;
  return value;
 };
 device=row(@"Audio",49);
 dsp=row(@"DSP load",74);
 overruns=row(@"Overruns",99);
 midi=row(@"MIDI inputs",134);
 notes=row(@"Selected track",159);
 external=row(@"Last external",194);
 external.lineBreakMode=NSLineBreakByTruncatingMiddle;
 activity=label(view,@"Session ready",NSMakeRect(18,230,282,22),12,Layout::muted);
 return self;
}
-(void)refreshStats{
 updateLabel(device,[NSString stringWithFormat:@"%.1f kHz · %u frames",rate/1000.,renderStats.blockSize.load()]);
 updateLabel(dsp,[NSString stringWithFormat:@"%.1f%%",renderStats.loadPermille.load()/10.]);
 updateLabel(overruns,@(renderStats.overruns.load()).stringValue);
 updateLabel(midi,@(midiSourceCount.load()).stringValue);
 auto track=engine.current();
 updateLabel(notes,track?[NSString stringWithFormat:@"%u on · %u off",track->port.on.load(),track->port.off.load()]:@"—");
 NSDictionary *last=lastExternalAction();
 NSString *client=last[@"client"]==NSNull.null?@"Unnamed":last[@"client"];
 NSString *command=last[@"action"]?:last[@"command"];
 updateLabel(external,last?[NSString stringWithFormat:@"%@ · %@",client,command]:@"—");
 external.toolTip=last?[NSString stringWithFormat:@"%@ · %@ · %@",client,command,last[@"status"]]:nil;
 activity.toolTip=activity.stringValue;
}
-(void)tick:(double)now{
 if(!self.shown||now<nextUpdate)return;
 nextUpdate=now+.25;
 [self refreshStats];
}
@end
