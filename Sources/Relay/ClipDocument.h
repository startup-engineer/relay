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
static bool decodeClip(NSDictionary *doc,Clip &clip){
 if(![doc isKindOfClass:NSDictionary.class]||!integerIn(doc[@"bars"],1,16)||
    !clipFlag(doc[@"enabled"])||!clipFlag(doc[@"loop"]))return false;
 NSArray *notes=doc[@"notes"];
 if(![notes isKindOfClass:NSArray.class]||notes.count>Clip::limit)return false;
 clip.length=[doc[@"bars"] unsignedIntValue]*BeatClock::bar;
 clip.enabled=[doc[@"enabled"] boolValue];clip.loop=[doc[@"loop"] boolValue];
 for(NSDictionary *n in notes){
  if(![n isKindOfClass:NSDictionary.class]||!integerIn(n[@"tick"],0,clip.length-1)||
     !integerIn(n[@"duration"],1,clip.length)||!integerIn(n[@"key"],0,127)||
     !integerIn(n[@"velocity"],1,127)||!clip.add([n[@"tick"] unsignedIntValue],
       [n[@"duration"] unsignedIntValue],[n[@"key"] unsignedIntValue],[n[@"velocity"] unsignedIntValue]))return false;
 }
 return clip.compile();
}
static inline NSDictionary *emptyClip(){
 return @{@"bars":@1,@"enabled":@YES,@"loop":@YES,@"notes":@[]};
}
