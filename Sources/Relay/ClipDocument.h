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
static bool decodeClip(NSDictionary *doc,Clip &clip,bool compile=true){
 if(![doc isKindOfClass:NSDictionary.class]||!clipFlag(doc[@"enabled"])||!clipFlag(doc[@"loop"]))return false;
 NSArray *parts=doc[@"placements"];
 if(!integerIn(doc[@"bars"],1,parts?maxLaneBars:16))return false;
 clip.length=[doc[@"bars"] unsignedIntValue]*BeatClock::bar;
 clip.enabled=[doc[@"enabled"] boolValue];clip.loop=[doc[@"loop"] boolValue];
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
  unsigned start=[part[@"startTick"] unsignedIntValue],length=[part[@"bars"] unsignedIntValue]*BeatClock::bar;
  if(length>clip.length-start)return false;
  end=start+length;
  if([part[@"enabled"] isEqual:@NO]){
   Clip silent;silent.length=length;
   if(!appendNotes(part,0,silent)||!silent.compile())return false;
  }else if(!appendNotes(part,start,clip))return false;
 }
 return !compile||clip.compile();
}
static inline bool hasMidi(NSDictionary *doc){return [doc[@"placements"] count]||[doc[@"notes"] count];}
static inline NSDictionary *emptyClip(){
 return @{@"bars":@1,@"enabled":@YES,@"loop":@YES,@"notes":@[]};
}
