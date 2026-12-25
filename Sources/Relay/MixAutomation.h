#pragma once
#include "AutomationCurve.h"

// Names and stable IDs are resolved while building the graph. The published
// routes own both the immutable curve and its independent atomic readback.
enum class MixTarget : unsigned { Gain, Pan, Mute, Send };
struct RustRoutes;
struct RustMixValue;
extern "C" {
 const RustMixValue *relay_routes_automate(RustRoutes*,unsigned,MixTarget,unsigned,const RustAutomationCurve*);
 float relay_routes_value(const RustMixValue*);
}

class MixAutomation {
 struct Reading { NSDictionary *target; const RustMixValue *level; };
 std::vector<std::vector<Reading>> tracks;
public:
 void bind(RustRoutes *routes,unsigned index,NSDictionary *lane,unsigned destination){
  NSDictionary *target=lane[@"target"];
  NSString *kind=target[@"kind"];
  MixTarget key;
  if([kind isEqual:@"gain"])key=MixTarget::Gain;
  else if([kind isEqual:@"pan"])key=MixTarget::Pan;
  else if([kind isEqual:@"mute"])key=MixTarget::Mute;
  else if([kind isEqual:@"send"])key=MixTarget::Send;
  else [NSException raise:NSInvalidArgumentException format:@"Unknown mixer automation target"];
  AutomationCurve curve(lane[@"points"],key==MixTarget::Pan?-1:0,1);
  auto level=relay_routes_automate(routes,index,key,destination,curve.get());
  require(level,@"Check automation destinations and 64 MiB mix automation buffer limit");
  if(index>=tracks.size())tracks.resize(index+1);
  tracks[index].push_back({target,level});
 }
 NSNumber *value(unsigned index,NSDictionary *target) const {
  if(index<tracks.size())for(auto &entry:tracks[index]){
   if(![entry.target isEqual:target])continue;
   float value=relay_routes_value(entry.level);
   if(std::isfinite(value))return @(value);
   break;
  }
  return nil;
 }
 void swap(MixAutomation &other) noexcept{tracks.swap(other.tracks);}
};
