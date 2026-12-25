// Record and arm commands always go through the same revision-checked
// controller as external clients. No timers write transport or project state.
static RelayButton *recordKey,*overdubKey;

@interface RecordingPanel:Canvas{
 NSTextField *count;
 RelayButton *retry,*relocate,*discard;
 unsigned lastCount,lastPass;
 bool lastOverload;
}
-(void)sync;
-(void)updateCount;
@end
static RecordingPanel *recordPanel;

@implementation RecordingPanel
-(instancetype)initWithFrame:(NSRect)frame{
 if(!(self=[super initWithFrame:frame]))return nil;
 count=label(self,@"",NSMakeRect(4,5,90,21),11,RelayStyle::Text);
 count.font=RelayStyle::plex(11,true);
 retry=cap(self,@"Retry",NSMakeRect(95,0,44,24),@selector(commitTake:));
 retry.toolTip=@"Commit take at its original position";
 relocate=cap(self,@"At cursor",NSMakeRect(140,0,62,24),@selector(commitTake:),1);
 relocate.toolTip=@"Move take to the playhead and commit";
 discard=cap(self,@"Discard…",NSMakeRect(203,0,62,24),@selector(discardTake:));
 return self;
}
-(void)sync{
 bool pending=hasPendingTake();
 self.hidden=!recording;
 discard.enabled=recording&&!recording->working;
 retry.hidden=relocate.hidden=!pending;
 [count setFrameSize:NSMakeSize(pending?90:194,21)];
 lastCount=UINT_MAX;
 if(!self.hidden)[self updateCount];
}
-(void)updateCount{
 if(!recording)return;
 if(auto *audio=recording->audio.get()){
  unsigned tenths=unsigned(audio->length.load()*10/rate);
  bool failed=audio->failed.load();
  if(lastCount==tenths&&lastOverload==failed)return;
  lastCount=tenths;lastOverload=failed;
  NSString *state=failed?@"Failed":recording->working?(audio->length.load()?@"Saving":@"Preparing"):
                  hasPendingTake()?@"Pending":@"Audio";
  count.stringValue=[NSString stringWithFormat:@"%@ · %u.%u s",state,tenths/10,tenths%10];
  count.accessibilityLabel=count.stringValue;
  return;
 }
 unsigned notes=recordedNotes();
 unsigned pass=recording->loopEnd?std::max(1u,recording->capture.pass.load()):0;
 bool overload=recording->capture.replay.overloaded();
 if(lastCount==notes&&lastPass==pass&&lastOverload==overload)return;
 lastCount=notes;lastPass=pass;lastOverload=overload;
 NSString *mode=hasPendingTake()?@"Pending":overload?@"Preview off":recording->mode.capitalizedString;
 NSString *prefix=pass&&!hasPendingTake()?[NSString stringWithFormat:@"%@ · Pass %u",mode,pass]:mode;
 count.stringValue=[NSString stringWithFormat:@"%@ · %u",prefix,notes];
 count.accessibilityLabel=[count.stringValue stringByAppendingString:@" notes"];
}
@end

static void syncRecordingUI(){
 if(!recordKey)return;
 bool audio=recording&&recording->audio;
 if(!recording)for(unsigned i=0;i<engine.voices.size();i++){
  auto *v=engine.voices[i];
  if(v->armed&&v->route.feed!=AudioFeed::Midi){audio=true;break;}
 }
 NSString *mode=recording&&!audio?recording->mode:recordMode;
 overdubKey.state=[mode isEqual:@"overdub"];
 overdubKey.hidden=audio;
 overdubKey.enabled=!recording&&!audio;
 recordKey.enabled=!recording||!recording->working;
 overdubKey.toolTip=[NSString stringWithFormat:@"MIDI Arrangement Overdub · Current mode %@",mode.capitalizedString];
 recordKey.state=isRecording();
 recordKey.toolTip=hasPendingTake()?@"Retry pending take · F9":
                   isRecording()?@"Finish recording · F9":@"Arrangement Record · F9";
 recordKey.accessibilityLabel=recordKey.toolTip;
 [recordPanel sync];
 CGFloat y=recordPanel.hidden?23:8;
 [titleLabel setFrameOrigin:NSMakePoint(123,y)];
 [issueLabel setFrameOrigin:NSMakePoint(123,y)];
 for(TrackStrip *strip in scroll.rows)[strip syncArm];
}
static void buildRecordingUI(){
 recordKey=keyFace(header,RelayKey::Record,@"Arrangement Record",NSMakeRect(477,13.5,37,37),@selector(toggleRecord:));
 overdubKey=keyFace(header,RelayKey::Overdub,@"MIDI Arrangement Overdub",NSMakeRect(518,19,26,26),@selector(toggleOverdub:));
 recordPanel=[[RecordingPanel alloc]initWithFrame:NSMakeRect(119,32,265,26)];
 [header addSubview:recordPanel];
 syncRecordingUI();
}

static void submitRecord(NSDictionary *command){
 NSDictionary *result=desktopCommand(command);
 if(result[@"error"]){
  syncRecordingUI();
  showIssue(result[@"error"]);NSBeep();
 }
}
static void armStrip(RelayButton *key,NSEventModifierFlags modifiers){
 unsigned i=unsigned(key.tag);
 if(i>=scroll.rows.count||key.superview!=scroll.rows[i])return;
 submitRecord(@{@"op":@"track-arm",@"track":engine.project.tracks[i][@"id"],@"revision":projectRevision(),
                @"armed":@(!trackArmed(i)),@"additive":@((modifiers&NSEventModifierFlagCommand)!=0)});
}
@implementation Studio (Recording)
-(void)insertAudioTrack:(id)sender{
 submitRecord(@{@"op":@"audio-add",@"revision":projectRevision()});
}
-(void)armTrack:(RelayButton*)key{armStrip(key,NSApp.currentEvent.modifierFlags);}
-(void)toggleOverdub:(id)sender{
 submitRecord(@{@"op":@"record-mode",@"revision":projectRevision(),
                @"mode":[recordMode isEqual:@"overdub"]?@"replace":@"overdub"});
}
-(void)toggleRecord:(id)sender{
 if(recording&&recording->working)return;
 NSString *op=hasPendingTake()?@"record-commit":isRecording()?@"record-stop":@"record-start";
 submitRecord(@{@"op":op,@"revision":projectRevision()});
}
-(void)commitTake:(RelayButton*)button{
 if(!hasPendingTake())return;
 submitRecord(@{@"op":@"record-commit",@"revision":projectRevision(),@"atCursor":@(button.tag==1)});
}
-(void)discardTake:(id)sender{
 if(!isRecording()&&!hasPendingTake())return;
 NSString *revision=projectRevision();
 NSAlert *alert=[NSAlert new];
 alert.messageText=@"Discard this take?";
 alert.informativeText=@"The recording will be lost. Existing clips will stay unchanged.";
 [alert addButtonWithTitle:@"Keep Take"];
 [alert addButtonWithTitle:@"Discard"];
 [alert beginSheetModalForWindow:mainWindow completionHandler:^(NSModalResponse response){
  if(response==NSAlertSecondButtonReturn)submitRecord(@{@"op":@"record-cancel",@"revision":revision});
 }];
}
@end
