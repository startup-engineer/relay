#pragma once
#import <Foundation/Foundation.h>
#include "BeatClock.h"
#include "MediaLimits.h"
#include "RegionWindow.h"
#include "ClipDocument.h"
#include <algorithm>

// Pure preview over a committed, immutable RelayProject document. The caller
// owns the revision and supplies one operation ID for both preview and commit.
// No playback buffers, selection, history or mutable project objects live here.
namespace ArrangementRange {
struct Range {
 uint64_t start,end,destination;
 uint64_t destinationEnd()const{return destination+(end-start);}
};
struct Plan {
 Range ticks{};
 NSDictionary<NSString*,NSDictionary*> *changes=nil;
 NSString *error=nil;
 NSString *track=nil;
 NSDictionary<NSString*,NSArray*> *copies=nil;
};

using Slice=NSDictionary*(*)(NSDictionary*,bool,uint64_t,uint64_t,bool);
namespace Detail {
// Each lane is already sorted and non-overlapping. Reserve the entire target,
// including rests. Insert all copies at one index without sorting or shifting
// the original array once per clip. Frame arithmetic stays source-relative.
struct Bounds {uint64_t start,end,destination,destinationEnd;};
inline NSString *copyLane(NSArray *items,Bounds range,NSString *prefix,
                          NSMutableDictionary *patch,NSMutableArray *ids,NSDictionary *clip=nil,Slice slice=nullptr){
 const bool midi=clip!=nil;
 auto start=[&](NSDictionary *item){return [item[midi?@"startTick":@"startFrame"] unsignedLongLongValue];};
 auto end=[&](NSDictionary *item){
  return start(item)+(midi?midiDurationTicks(item):
                           [item[@"lengthFrames"] unsignedLongLongValue]);
 };
 // Sparse selections can miss thousands of placements. Only changed lanes
 // need the linear pass for ID collisions and copying the final array.
 auto firstAfter=[&](uint64_t position){
  NSUInteger lo=0,hi=items.count;
  while(lo<hi){
   NSUInteger mid=lo+(hi-lo)/2;
   if(end(items[mid])<=position)lo=mid+1;
   else hi=mid;
  }
  return lo;
 };
 NSUInteger insertion=firstAfter(range.destination);
 if(insertion<items.count&&start(items[insertion])<range.destinationEnd)
  return midi?@"midi_collision":@"audio_collision";
 NSMutableArray *copies=[NSMutableArray array];
 for(NSUInteger i=firstAfter(range.start);i<items.count;++i){
  NSDictionary *item=items[i];
  uint64_t a=start(item),b=end(item);
  if(a>=range.end)break;
  bool partial=midi&&(a<range.start||b>range.end);
  if(partial&&!slice)return @"partial_midi";
  uint64_t first=std::max(a,range.start),length=std::min(b,range.end)-first;
  uint64_t at=range.destination+(first-range.start);
  // Equal tick spans can differ by one frame at a fractional rate. Never
  // drop a source frame to force a copy into a shorter destination.
  if(at+length>range.destinationEnd)return @"audio_rounding_conflict";
  if(partial)item=slice(item,false,first,first+length,false);
  NSMutableDictionary *copy=[item mutableCopy];
  copy[@"id"]=[prefix stringByAppendingFormat:@"-%lu",(unsigned long)copies.count];
  if(midi)copy[@"startTick"]=@(at);
  else{
   copy[@"startFrame"]=@(at);
   copy[@"lengthFrames"]=@(length);
   shiftRegionSource(copy,first-a);
  }
  [ids addObject:copy[@"id"]];
  [copies addObject:[copy copy]];
 }
 if(!copies.count)return nil;
 if(!midi&&items.count+copies.count>4096)return @"region_limit";
 NSSet *newIDs=[NSSet setWithArray:[copies valueForKey:@"id"]];
 for(NSDictionary *item in items)if([newIDs containsObject:item[@"id"]])return @"id_conflict";
 NSMutableArray *merged=[items mutableCopy];
 [merged insertObjects:copies atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(insertion,copies.count)]];
 if(midi){
  NSMutableDictionary *lane=[clip mutableCopy];
  lane[@"placements"]=[merged copy];
  const uint64_t bars=(range.destinationEnd+BeatClock::bar-1)/BeatClock::bar;
  if(bars>[clip[@"bars"] unsignedLongLongValue])lane[@"bars"]=@(bars);
  patch[@"clip"]=[lane copy];
 }else patch[@"regions"]=[merged copy];
 return nil;
}
}

inline Plan duplicate(NSDictionary *document,NSArray<NSString*> *trackIDs,Range requested,
                      unsigned gridTicks,NSUUID *operation,NSDictionary *sourceEndTicks=nil,Slice slice=nullptr){
 constexpr uint64_t lastTick=UINT32_MAX/BeatClock::bar*BeatClock::bar;
 auto fail=[](NSString *error,NSString *track=nil){return Plan{{},nil,error,track};};
 if(!operation||!trackIDs.count||trackIDs.count>32||gridTicks>16*BeatClock::bar||
    requested.start>lastTick||requested.end>lastTick||requested.destination>lastTick)
  return fail(@"invalid_request");
 auto snap=[&](uint64_t t){return BeatClock::snap(t,gridTicks);};
 Range ticks{snap(requested.start),snap(requested.end),snap(requested.destination)};
 if(ticks.start>=ticks.end||ticks.end>lastTick||ticks.destinationEnd()>lastTick)return fail(@"invalid_range");
 if(ticks.destination<ticks.end&&ticks.destinationEnd()>ticks.start)return fail(@"overlapping_ranges");

 for(NSString *key in trackIDs)
  if(![key isKindOfClass:NSString.class]||!key.length)return fail(@"invalid_tracks");
 if([NSSet setWithArray:trackIDs].count!=trackIDs.count)return fail(@"invalid_tracks");
 NSMutableDictionary *tracks=[NSMutableDictionary dictionary];
 for(NSDictionary *row in document[@"tracks"])tracks[row[@"id"]]=row;
 NSDictionary *header=document[@"arrangement"];
 BeatClock clock{[header[@"sampleRate"] doubleValue],[document[@"bpm"] doubleValue]};
 uint64_t limit=[header[@"sampleRate"] unsignedLongLongValue]*MediaLimits::arrangementSeconds;
 NSMutableDictionary *changes=[NSMutableDictionary dictionary],*copies=[NSMutableDictionary dictionary];
 // Key order makes IDs and the first failure independent of UI row order.
 unsigned ordinal=0;
 for(NSString *key in [trackIDs sortedArrayUsingSelector:@selector(compare:)]){
  NSDictionary *row=tracks[key];
  if(!row)return fail(@"unknown_track",key);
  // Full sources play exactly once from zero. A missing decoded length
  // cannot establish that the selection and destination are both clear.
  if([row[@"loopEnabled"] boolValue]&&(!sourceEndTicks[key]||
      std::min(ticks.start,ticks.destination)<[sourceEndTicks[key] unsignedLongLongValue]))
   return fail(@"full_source_loop",key);
  NSString *prefix=[operation.UUIDString stringByAppendingFormat:@"-%u",ordinal++];
  NSMutableArray *ids=[NSMutableArray array];
  NSMutableDictionary *patch=[NSMutableDictionary dictionary];
  NSArray *regions=row[@"regions"];
  if(regions.count){
   if(!limit||clock.rate<=0||clock.bpm<=0)return fail(@"invalid_clock",key);
   Detail::Bounds frames{clock.frame(ticks.start),clock.frame(ticks.end),
                         clock.frame(ticks.destination),clock.frame(ticks.destinationEnd())};
   if(frames.end>limit||frames.destinationEnd>limit)return fail(@"audio_range_limit",key);
   NSString *error=Detail::copyLane(regions,frames,[prefix stringByAppendingString:@"-a"],patch,ids);
   if(error)return fail(error,key);
  }
  NSDictionary *clip=midiLaneForTrack(row);
  if(clip[@"placements"]){
   Detail::Bounds bounds{ticks.start,ticks.end,ticks.destination,ticks.destinationEnd()};
   NSString *error=Detail::copyLane(clip[@"placements"],bounds,[prefix stringByAppendingString:@"-m"],patch,ids,clip,slice);
   if(error)return fail(error,key);
  }
  if(patch.count){changes[key]=[patch copy];copies[key]=[ids copy];}
 }
 if(!changes.count)return fail(@"empty_range");
 return {ticks,[changes copy],nil,nil,[copies copy]};
}
}
