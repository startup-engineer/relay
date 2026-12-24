#pragma once
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <array>

// Per-thread diagnostics. Workers return durations, never a reference
// to this object. All timestamps are monotonic seconds, all durations are ms.
struct DesktopStats {
 // Stage records contain only counters. Build dictionaries on a status read
 // or a slow display interval, never for each lane draw or parameter.
 enum Stage { Instantiate, Initialize, Catalog, Restore, Snapshot, ReadParameters,
              Editor, Dispose, Refresh, LanePaint, Motion, StageCount };
 struct Timer {
  DesktopStats &stats;
  Stage stage;
  double start=CACurrentMediaTime();
  ~Timer(){stats.record(stage,start,CACurrentMediaTime());}
 };
 Timer measure(Stage stage){return {*this,stage};}

 void record(Stage stage,double start,double end){
  auto &s=stages[stage];
  ++s.count;
  s.last=(end-start)*1000;
  s.total+=s.last;
  s.peak=std::max(s.peak,s.last);
  // A modal run loop may have delivered a display callback inside the scope.
  if(previous)interval[stage]+=(end-std::max(previous,start))*1000;
  if(stage==Refresh){
   awaitingPaint=end;
   firstPaint=0;
  }else if(stage==LanePaint&&awaitingPaint){
   firstPaint=(end-awaitingPaint)*1000;
   awaitingPaint=0;
  }
 }
 NSDictionary *stageStats()const{
  NSMutableDictionary *out=[NSMutableDictionary dictionary];
  for(unsigned i=0;i<StageCount;i++){
   const auto &s=stages[i];
   if(s.count)out[name(i)]=@{@"count":@(s.count),@"lastMs":@(s.last),
                             @"totalMs":@(s.total),@"maxMs":@(s.peak)};
  }
  return out;
 }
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
   NSMutableDictionary *work=[NSMutableDictionary dictionary];
   for(unsigned i=0;i<StageCount;i++)if(interval[i]>0)work[name(i)]=@(interval[i]);
   [recent addObject:@{@"gapMs":@(lastGap),@"stageMs":work,@"lastEvent":lastEvent,
    @"sinceEventMs":@((now-eventTime)*1000),@"sinceLaunchMs":@((now-launchTime)*1000)}];
  }
  interval.fill(0);
  previous=visible?now:0;
 }
 NSDictionary *timings()const{
  return @{@"window":@(window),@"devicesWorker":@(devices),@"startOutputWorker":@(startOutput),
   @"instrumentScanWorker":@(scan),@"refreshToFirstLanePaint":@(firstPaint),@"refreshToDisplay":@(firstDisplay),
   @"documentWorker":@(load.read),@"decodeWorker":@(load.decode),@"firstPagesWorker":@(load.pages),
   @"install":@(load.install),@"refresh":@(load.refresh)};
 }
private:
 static NSString *name(unsigned i){
  static NSString *const names[]={@"auInstantiate",@"auInitialize",@"auCatalog",@"auRestore",
    @"auSnapshot",@"auReadParameters",@"auEditor",@"auDispose",@"refresh",@"lanePaint",@"motion"};
  static_assert(sizeof(names)/sizeof(*names)==StageCount);
  return names[i];
 }
 struct Summary {uint64_t count=0;double last=0,total=0,peak=0;};
 std::array<Summary,StageCount> stages{};
 std::array<double,StageCount> interval{};
 double awaitingPaint=0,firstPaint=0;
 NSString *lastEvent=@"launch";
 double launchTime=0,eventTime=0,refreshTime=0,previous=0;
};
