#pragma once
#import <Foundation/Foundation.h>

// Keep the source window fixed when cutting a repeating clip. Its phase
// is relative to that window, independent of where the clip is placed.
static inline void shiftRegionSource(NSMutableDictionary *r,int64_t delta){
 int64_t period=[r[@"repeatFrames"] longLongValue];
 if(period){
  int64_t phase=[r[@"phaseFrames"] longLongValue]+delta;
  r[@"phaseFrames"]=@((phase%period+period)%period);
 }else r[@"sourceOffsetFrames"]=@([r[@"sourceOffsetFrames"] longLongValue]+delta);
}
