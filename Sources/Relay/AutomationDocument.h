#pragma once
#include "ClipDocument.h"
#include "AutomationCurve.h"

// Bound both retained documents and the number of realtime bindings. Track
// and device identities stay in the document, never in the audio callback.
namespace Automation {
constexpr NSUInteger maxLanes=128, maxPoints=131072;

static bool validTarget(NSDictionary *target){
 if(![target isKindOfClass:NSDictionary.class])return false;
 id kind=target[@"kind"];
 if([kind isEqual:@"send"])
  return target.count==2&&[target[@"return"] isKindOfClass:NSString.class]&&[target[@"return"] length];
 if([kind isEqual:@"instrument"]||[kind isEqual:@"insert"]){
  if(!integerIn(target[@"parameter"],0,UINT32_MAX))return false;
  if([kind isEqual:@"instrument"])return target.count==2;
  return target.count==3&&[target[@"device"] isKindOfClass:NSString.class]&&[target[@"device"] length];
 }
 return target.count==1&&([kind isEqual:@"gain"]||[kind isEqual:@"pan"]||[kind isEqual:@"mute"]);
}
static inline NSDictionary *laneFor(NSArray *lanes,NSDictionary *target){
 for(NSDictionary *lane in lanes)if([lane[@"target"] isEqual:target])return lane;
 return nil;
}
static bool validPoints(NSArray *points,double min,double max,bool stepped){
 if(![points isKindOfClass:NSArray.class]||!points.count||points.count>maxPoints)return false;
 int64_t last=-1;
 for(NSDictionary *p in points){
  if(![p isKindOfClass:NSDictionary.class]||p.count!=3||!integerIn(p[@"tick"],0,UINT32_MAX))return false;
  int64_t tick=[p[@"tick"] longLongValue];
  if(tick<=last)return false;
  last=tick;
  NSNumber *v=p[@"value"];
  if(![v isKindOfClass:NSNumber.class]||clipFlag(v)||!(v.doubleValue>=min&&v.doubleValue<=max))return false;
  if(stepped&&std::floor(v.doubleValue)!=v.doubleValue)return false;
  if(![p[@"shape"] isEqual:@"hold"]&&(stepped||![p[@"shape"] isEqual:@"linear"]))return false;
 }
 return true;
}
static bool validLanes(NSDictionary *row){
 NSArray *lanes=row[@"automation"];
 if(!lanes)return true;
 if(![lanes isKindOfClass:NSArray.class]||!lanes.count||lanes.count>maxLanes)return false;
 NSMutableSet *seen=[NSMutableSet set];
 NSUInteger total=0;
 for(NSDictionary *lane in lanes){
  if(![lane isKindOfClass:NSDictionary.class]||lane.count!=3||!clipFlag(lane[@"enabled"]))return false;
  NSDictionary *t=lane[@"target"];
  if(!validTarget(t)||[seen containsObject:t])return false;
  [seen addObject:t];
  NSString *kind=t[@"kind"];
  bool instrument=[kind isEqual:@"instrument"],insert=[kind isEqual:@"insert"];
  if(instrument&&![row[@"kind"] isEqual:@"instrument"])return false;
  if(insert){
   bool found=false;
   if(![row[@"inserts"] isKindOfClass:NSArray.class])return false;
   for(NSDictionary *fx in row[@"inserts"])
    if([fx isKindOfClass:NSDictionary.class]&&[fx[@"id"] isEqual:t[@"device"]])found=true;
   if(!found)return false;
  }
  if(!validPoints(lane[@"points"],instrument||insert?-FLT_MAX:[kind isEqual:@"pan"]?-1:0,
                  instrument||insert?FLT_MAX:1,[kind isEqual:@"mute"]))return false;
  total+=[lane[@"points"] count];
  if(total>maxPoints)return false;
 }
 return true;
}
// Disabled lanes retain their destination too. Check the union with static
// sends so enabling a previously silent edge can never introduce feedback.
static bool validRouting(NSArray *tracks){
 NSMutableDictionary *buses=[NSMutableDictionary dictionary];
 for(unsigned i=0;i<tracks.count;i++)
  if([tracks[i][@"kind"] isEqual:@"return"])buses[tracks[i][@"id"]]=@(i);
 uint32_t paths[32]={};
 for(unsigned i=0;i<tracks.count;i++){
  auto link=[&](NSString *key){
   NSNumber *to=buses[key];
   if(!to)return false;
   paths[i]|=1u<<to.unsignedIntValue;
   return true;
  };
  for(NSString *key in tracks[i][@"sends"])if(!link(key))return false;
  for(NSDictionary *lane in tracks[i][@"automation"]){
   NSString *key=lane[@"target"][@"return"];
   if(key&&!link(key))return false;
  }
 }
 for(unsigned k=0;k<tracks.count;k++)
  for(unsigned i=0;i<tracks.count;i++)
   if(paths[i]&(1u<<k))paths[i]|=paths[k];
 for(unsigned i=0;i<tracks.count;i++)if(paths[i]&(1u<<i))return false;
 return true;
}
}
