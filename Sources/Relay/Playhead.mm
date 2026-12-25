#import <QuartzCore/QuartzCore.h>

// Layer-backed sibling of static editor content. Never intercept note or cut gestures.
@interface Playhead : NSView
@end
@implementation Playhead
-(NSView*)hitTest:(NSPoint)point{return nil;}
@end

static Playhead *playhead(NSView *parent,CGFloat y,CGFloat height,unsigned color){
 Playhead *line=[[Playhead alloc]initWithFrame:NSMakeRect(0,y,1,height)];
 line.wantsLayer=YES;line.layer.backgroundColor=ink(color).CGColor;
 line.hidden=YES;[parent addSubview:line];return line;
}
static void moveLine(Playhead *line,CGFloat x){
 if(x<0){if(!line.hidden)line.hidden=YES;return;}
 if(line.hidden)line.hidden=NO;
 if(line.frame.origin.x!=x)[line setFrameOrigin:NSMakePoint(x,line.frame.origin.y)];
}
// Observe the main loop immediately before it parks and immediately after
// it wakes. Do not include AppKit's earlier before-waiting work in idle time.
static void observeDisplayWait(CFRunLoopActivity activity,CFIndex order){
 auto observer=CFRunLoopObserverCreateWithHandler(nullptr,activity,true,order,
  ^(CFRunLoopObserverRef,CFRunLoopActivity phase){
   if(uiStats.awaitingDisplay())uiStats.runLoop(phase,CACurrentMediaTime());
  });
 CFRunLoopAddObserver(CFRunLoopGetMain(),observer,kCFRunLoopCommonModes);
 CFRelease(observer);
}
static void startDisplayLink(NSView *view,id target,SEL action){
 static dispatch_once_t once;
 dispatch_once(&once,^{
  observeDisplayWait(kCFRunLoopBeforeWaiting,LONG_MAX);
  observeDisplayWait(kCFRunLoopAfterWaiting,LONG_MIN);
 });
 if(@available(macOS 14.0,*)){
  CADisplayLink *link=[view displayLinkWithTarget:target selector:action];
  [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
 }else{
  NSTimer *timer=[NSTimer timerWithTimeInterval:1./60 target:target selector:action userInfo:nil repeats:YES];
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
 }
}
static double displayedFrame(){
 return engine.transport.displayFrame(mach_absolute_time(),midiClock.framesPerTick);
}
