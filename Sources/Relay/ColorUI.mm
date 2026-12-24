// Each menu captures its target and revision at opening. The command layer
// rejects the edit if the session changes while a picker is open.
@interface ColorGrid:NSView
@property(nonatomic,copy) NSDictionary *targetEdit;
@property(nonatomic,copy) NSString *revision;
@property(nonatomic) unsigned current;
@end
@implementation ColorGrid
-(BOOL)isFlipped{return YES;}
-(NSRect)cell:(unsigned)i{return NSMakeRect(12+(i%10)*22,4+(i/10)*22,20,20);}
-(void)drawRect:(NSRect)dirty{
 unsigned i=0;
 for(auto &row:TrackColors::palette)for(unsigned color:row){
  NSRect rect=[self cell:i++];
  [ink(color)setFill];NSRectFill(rect);
  if(color==_current){
   [ink(TrackColors::foreground(color))setFill];
   NSFrameRectWithWidth(NSInsetRect(rect,2,2),1.5);
  }
 }
}
-(void)apply:(id)value{
 NSMutableDictionary *edit=[_targetEdit mutableCopy];edit[@"color"]=value;
 NSDictionary *result=desktopCommand(@{@"op":@"colors-set",@"revision":_revision,@"edits":@[edit]});
 if(result[@"error"]){activity.stringValue=result[@"error"];NSBeep();}
}
-(void)mouseDown:(NSEvent*)event{
 NSPoint p=[self convertPoint:event.locationInWindow fromView:nil];
 for(unsigned i=0;i<60;i++)if(NSPointInRect(p,[self cell:i])){
  [self.enclosingMenuItem.menu cancelTracking];
  [self apply:TrackColors::hex(TrackColors::palette[i/10][i%10])];
  return;
 }
}
-(void)resetColor:(id)sender{[self apply:NSNull.null];}
-(void)customColor:(id)sender{
 NSAlert *alert=[NSAlert new];alert.messageText=@"Custom color";
 alert.informativeText=@"Enter an sRGB hex color (#RRGGBB).";
 auto field=[[NSTextField alloc]initWithFrame:NSMakeRect(0,0,230,26)];
 field.stringValue=TrackColors::hex(_current);
 alert.accessoryView=field;alert.window.initialFirstResponder=field;
 [alert addButtonWithTitle:@"Apply"];[alert addButtonWithTitle:@"Cancel"];
 if(alert.runModal==NSAlertFirstButtonReturn)[self apply:field.stringValue];
}
@end
static NSMenu *colorMenu(NSString *track,NSString *region,bool clip){
 NSUInteger index=[[engine.project.tracks valueForKey:@"id"] indexOfObject:track];
 if(index==NSNotFound)return nil;
 NSDictionary *t=engine.project.tracks[index];
 NSMutableDictionary *edit=[@{@"track":track} mutableCopy];
 NSString *value=clip?t[@"clipColor"]:nil;
 if(region){
  edit[@"region"]=region;
  for(NSDictionary *r in t[@"regions"])if([r[@"id"] isEqual:region]){value=r[@"color"];break;}
 }else if(clip)edit[@"clip"]=@YES;
 auto grid=[[ColorGrid alloc]initWithFrame:NSMakeRect(0,0,244,140)];
 grid.current=value?TrackColors::rgb(value):TrackColors::base(t);
 grid.revision=projectRevision();grid.targetEdit=edit;
 NSMenu *menu=[NSMenu new];
 [menu addItemWithTitle:region||clip?@"Clip Color":@"Track Color" action:NULL keyEquivalent:@""];
 [menu addItemWithTitle:@"" action:NULL keyEquivalent:@""].view=grid;
 [menu addItemWithTitle:@"Custom Color…" action:@selector(customColor:) keyEquivalent:@""].target=grid;
 [menu addItemWithTitle:region||clip?@"Use Track Color":@"Automatic" action:@selector(resetColor:) keyEquivalent:@""].target=grid;
 return menu;
}
