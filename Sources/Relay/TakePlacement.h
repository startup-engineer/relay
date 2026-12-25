#pragma once
#include "MidiTake.h"

// Keep performance timing relative to the first recorded frame, including
// rests. The current piano roll stores whole bars and at most 256 attacks per
// clip. Prefer the longest segment that fits, splitting sustained notes only
// at a necessary clip boundary.
namespace TakePlacement {
static NSArray *segments(const ProjectNote *notes,unsigned count,uint64_t start,uint64_t length){
 constexpr uint64_t bar=BeatClock::bar;
 for(unsigned i=0;i<count;i++)
  length=std::max(length,uint64_t(notes[i].tick)+notes[i].duration);
 const auto bars=(length+bar-1)/bar;
 require(start+bars*bar<=uint64_t(maxLaneBars)*bar,@"Move this take earlier in the arrangement");
 NSMutableArray *parts=[NSMutableArray array];
 std::vector<ProjectNote> held;
 unsigned cursor=0;
 for(uint64_t offset=0;offset<bars*bar;){
  uint64_t end=std::min(offset+16*bar,bars*bar);
  unsigned next=cursor;
  while(next<count&&notes[next].tick<end){
   if(next-cursor+held.size()==Clip::limit){
    end=(notes[next].tick/bar)*bar;
    require(end>offset,@"This take exceeds 256 notes in a bar. Read the pending notes before discarding.");
    while(next>cursor&&notes[next-1].tick>=end)--next;
    break;
   }
   ++next;
  }
  NSMutableArray *events=[NSMutableArray array];
  std::vector<ProjectNote> tails;
  auto add=[&](ProjectNote n){
   const uint64_t on=std::max<uint64_t>(n.tick,offset),off=uint64_t(n.tick)+n.duration;
   [events addObject:@{@"tick":@(on-offset),@"duration":@(std::min(off,end)-on),
                       @"key":@(n.key),@"velocity":@(n.velocity)}];
   if(off>end)tails.push_back(n);
  };
  for(auto n:held)add(n);
  while(cursor<next)add(notes[cursor++]);
  held.swap(tails);
  if(events.count)[parts addObject:@{@"startTick":@(start+offset),@"bars":@((end-offset)/bar),@"notes":events}];
  offset=end;
 }
 return parts;
}

static NSArray *segments(const MidiTake &take,uint64_t start,uint64_t length){
 return segments(take.notes(),take.count(),start,length);
}

static NSDictionary *lane(NSDictionary *row,NSArray *segments){
 NSDictionary *old=row[@"clip"];
 bool populated=hasMidi(old);
 require(!populated||![old[@"loop"] boolValue],@"Choose Play MIDI Lane Once and retry in an empty range");
 require(!populated||[old[@"enabled"] boolValue],@"Enable this MIDI lane before placing the take");
 NSMutableArray *parts=[old[@"placements"] mutableCopy]?:[NSMutableArray array];
 if(populated&&!parts.count){
  [parts addObject:@{@"name":row[@"name"],@"startTick":@0,@"id":@"original",
                     @"enabled":@YES,@"bars":old[@"bars"],@"notes":old[@"notes"]}];
 }
 for(NSDictionary *segment in segments){
  NSMutableDictionary *clip=[segment mutableCopy];
  clip[@"id"]=NSUUID.UUID.UUIDString;
  clip[@"name"]=[row[@"name"] stringByAppendingString:@" Take"];
  clip[@"enabled"]=@YES;
  [parts addObject:clip];
 }
 [parts sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
  return [a[@"startTick"] compare:b[@"startTick"]];
 }];
 uint64_t end=0;
 for(NSDictionary *clip in parts){
  uint64_t start=[clip[@"startTick"] unsignedLongLongValue];
  require(start>=end,@"Take overlaps a MIDI clip. Choose an empty position and retry at the cursor.");
  end=start+[clip[@"bars"] unsignedIntValue]*BeatClock::bar;
 }
 auto bars=std::max<uint64_t>([old[@"bars"] unsignedIntValue],(end+BeatClock::bar-1)/BeatClock::bar);
 return @{@"bars":@(bars),@"placements":parts,@"loop":@NO,@"enabled":@YES};
}
}
