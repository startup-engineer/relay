#pragma once
#import <Foundation/Foundation.h>
#include "Clip.h"

static bool integerIn(id x,unsigned low,unsigned high){
 if(![x isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)x)==CFBooleanGetTypeID())return false;
 double v=[x doubleValue];
 return v>=low&&v<=high&&std::floor(v)==v;
}
static bool clipFlag(id x){
 return [x isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)x)==CFBooleanGetTypeID();
}
// Local note coordinates stay independent of placement. Only the compiled
// schedule uses absolute ticks. Non-overlap and the per-clip density bound
// keep the maximum event count per audio block independent of song length.
static constexpr unsigned maxLaneBars=UINT32_MAX/BeatClock::bar;
// One hour at the maximum tempo, independent of sparse placement offsets.
static constexpr unsigned maxSourcePasses=4500;
static bool appendNotes(NSDictionary *part,unsigned start,Clip &clip){
 if(!integerIn(part[@"bars"],1,16)||!clipFlag(part[@"enabled"]))return false;
 unsigned length=[part[@"bars"] unsignedIntValue]*BeatClock::bar;
 NSArray *notes=part[@"notes"];
 if(![notes isKindOfClass:NSArray.class]||notes.count>Clip::limit)return false;
 for(NSDictionary *n in notes){
  if(![n isKindOfClass:NSDictionary.class]||!integerIn(n[@"tick"],0,length-1)||
     !integerIn(n[@"duration"],1,length-[n[@"tick"] unsignedIntValue])||
     !integerIn(n[@"key"],0,127)||!integerIn(n[@"velocity"],1,127)||
     !clip.add(start+[n[@"tick"] unsignedIntValue],[n[@"duration"] unsignedIntValue],
               [n[@"key"] unsignedIntValue],[n[@"velocity"] unsignedIntValue]))return false;
 }
 return true;
}
static inline unsigned midiDurationTicks(NSDictionary *part){
 return part[@"durationTicks"]?[part[@"durationTicks"] unsignedIntValue]:[part[@"bars"] unsignedIntValue]*BeatClock::bar;
}
static bool placeNotes(NSDictionary *part,unsigned start,unsigned duration,Clip &clip){
 unsigned period=[part[@"bars"] unsignedIntValue]*BeatClock::bar;
 bool enabled=[part[@"enabled"] isEqual:@YES];
 if(enabled&&duration==period)return appendNotes(part,start,clip);
 Clip source;source.length=period;
 if(!appendNotes(part,0,source))return false;
 if(!enabled)return source.compile();
 if(!source.size)return true;
 // Reject unbounded expansion before allocating the projected notes.
 constexpr unsigned maxProjected=maxSourcePasses*Clip::limit;
 uint64_t reserve=((uint64_t(duration)+period-1)/period)*source.size;
 if(clip.size+reserve>maxProjected)return false;
 clip.notes.resize(clip.size+reserve);
 size_t n=relay_clip_place(source.notes.data(),source.size,period/BeatClock::bar,start,duration,
                          clip.notes.data()+clip.size,reserve);
 if(n>reserve)return false;
 clip.size+=unsigned(n);clip.notes.resize(clip.size);
 return true;
}
static bool decodeClip(NSDictionary *doc,Clip &clip,bool compile=true){
 if(![doc isKindOfClass:NSDictionary.class]||!clipFlag(doc[@"enabled"])||!clipFlag(doc[@"loop"])||[doc[@"loop"] boolValue]||doc[@"durationTicks"])return false;
 NSArray *parts=doc[@"placements"];
 if(!integerIn(doc[@"bars"],1,parts?maxLaneBars:16))return false;
 clip.length=[doc[@"bars"] unsignedIntValue]*BeatClock::bar;
 clip.enabled=[doc[@"enabled"] boolValue];clip.loop=false;
 if(!parts)return appendNotes(doc,0,clip)&&(!compile||clip.compile());
 if(doc[@"notes"]||![parts isKindOfClass:NSArray.class]||!parts.count)return false;
 NSMutableSet *ids=[NSMutableSet set];
 unsigned end=0;
 for(NSDictionary *part in parts){
  if(![part isKindOfClass:NSDictionary.class]||part[@"placements"]||part[@"loop"]||
     ![part[@"id"] isKindOfClass:NSString.class]||![part[@"id"] length]||[ids containsObject:part[@"id"]]||
     ![part[@"name"] isKindOfClass:NSString.class]||![part[@"name"] length]||
     !integerIn(part[@"startTick"],end,clip.length-1)||!integerIn(part[@"bars"],1,16))return false;
  [ids addObject:part[@"id"]];
  unsigned start=[part[@"startTick"] unsignedIntValue];
  if(part[@"durationTicks"]&&!integerIn(part[@"durationTicks"],1,std::min(clip.length-start,maxSourcePasses*BeatClock::bar)))return false;
  unsigned length=midiDurationTicks(part);
  if(length>clip.length-start||!placeNotes(part,start,length,clip))return false;
  end=start+length;
 }
 return !compile||clip.compile();
}
static inline bool hasMidi(NSDictionary *doc){return [doc[@"placements"] count]||[doc[@"notes"] count];}
// Project and wire formats may still store one pattern directly on the
// track. Expose it as a stable placement without mutating the saved row.
// Empty drafts have no placement. Authored silent placements stay intact.
static inline NSDictionary *midiLane(NSDictionary *clip,NSString *trackName){
 if(clip[@"placements"]||![clip[@"notes"] count])return clip;
 NSMutableDictionary *part=[clip mutableCopy];
 [part removeObjectForKey:@"loop"];
 [part addEntriesFromDictionary:@{@"id":@"original",@"startTick":@0,@"name":trackName?:@"MIDI"}];
 return @{@"bars":clip[@"bars"],@"loop":@NO,@"enabled":@YES,@"placements":@[[part copy]]};
}
static inline NSDictionary *midiLaneForTrack(NSDictionary *row){
 return midiLane(row[@"clip"],row[@"name"]);
}
static inline NSDictionary *emptyClip(){
 return @{@"bars":@1,@"enabled":@YES,@"loop":@NO,@"notes":@[]};
}
