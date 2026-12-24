#pragma once
#import <Foundation/Foundation.h>

// Main-thread display diagnostics. Workers return durations, never a reference
// to this object. All timestamps are monotonic seconds, all durations are ms.
struct DesktopStats {
 struct Load {
  double read=0,decode=0,pages=0,install=0,refresh=0;
 };
 Load load;
 double window=0,devices=0,startOutput=0,scan=0;
 uint64_t gaps=0;
 double lastGap=0,firstDisplay=0;
 NSMutableArray *recent=nil;

 void mark(NSString *event,double now){
  lastEvent=event;
  eventTime=now;
 }
 void launch(double now){
  launchTime=now;
  mark(@"launch",now);
 }
 void refreshed(Load timings,double now){
  load=timings;
  refreshTime=now;
  firstDisplay=0;
  mark(@"refresh",now);
 }
 void display(double now,bool visible){
  if(refreshTime){firstDisplay=(now-refreshTime)*1000;refreshTime=0;}
  if(visible&&previous&&now-previous>.050){
   ++gaps;
   lastGap=(now-previous)*1000;
   if(!recent)recent=[NSMutableArray array];
   if(recent.count==8)[recent removeObjectAtIndex:0];
   [recent addObject:@{@"gapMs":@(lastGap),@"lastEvent":lastEvent,
    @"sinceEventMs":@((now-eventTime)*1000),@"sinceLaunchMs":@((now-launchTime)*1000)}];
  }
  previous=visible?now:0;
 }
 NSDictionary *timings()const{
  return @{@"window":@(window),@"devicesWorker":@(devices),@"startOutputWorker":@(startOutput),
   @"instrumentScanWorker":@(scan),@"refreshToDisplay":@(firstDisplay),
   @"documentWorker":@(load.read),@"decodeWorker":@(load.decode),@"firstPagesWorker":@(load.pages),
   @"install":@(load.install),@"refresh":@(load.refresh)};
 }
private:
 NSString *lastEvent=@"launch";
 double launchTime=0,eventTime=0,refreshTime=0,previous=0;
};
