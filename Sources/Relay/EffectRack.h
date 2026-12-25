#pragma once
#include "Effect.h"
#include "InsertEdit.h"

// Only the document thread touches ownership. Rust borrows the stable
// pointers until a replacement plan is published at a block boundary.
using EffectHandle=std::shared_ptr<Effect>;
struct EffectRack {
 std::vector<EffectHandle> devices;

 unsigned index(NSString *key) const {
  for(unsigned i=0;i<devices.size();++i)if([devices[i]->descriptor[@"id"] isEqual:key])return i;
  [NSException raise:NSInvalidArgumentException format:@"Unknown insert"];
  return 0;
 }
 Effect &at(NSString *key) const {return *devices[index(key)];}
 void prepare(NSArray *order,EffectChain &chain,bool refresh=false){
  require(order.count==devices.size(),@"Invalid device order");
  std::vector<EffectBinding> bindings;
  for(unsigned i=0;i<devices.size();++i){
   auto &fx=devices[i];
   require([fx->descriptor[@"id"] isEqual:order[i][@"id"]],@"Effect identity mismatch");
   bindings.push_back({fx.get(),Effect::process,bool([order[i][@"bypass"] boolValue]),refresh?fx->refreshLatency():fx->latency()});
  }
  require(chain.prepare(bindings),@"Unsupported effect latency or chain capacity");
 }
 void load(NSArray *order,double sampleRate,EffectChain &chain){
  for(NSDictionary *row in order)devices.push_back(std::make_shared<Effect>(row,sampleRate));
  prepare(order,chain);
 }
 NSDictionary *snapshot(unsigned i,NSArray *order) const {
  NSMutableDictionary *d=[devices[i]->snapshot() mutableCopy];
  d[@"bypass"]=order[i][@"bypass"];
  return [d copy];
 }
 NSArray *state(NSArray *order) const {
  NSMutableArray *out=[NSMutableArray array];
  for(unsigned i=0;i<devices.size();++i)[out addObject:snapshot(i,order)];
  return [out copy];
 }
 NSArray *describe(NSArray *order) const {
  if(!devices.size())return @[];
  NSMutableArray *out=[NSMutableArray array];
  for(unsigned i=0;i<devices.size();++i){
   auto &fx=*devices[i];
   NSMutableDictionary *d=[[order[i] dictionaryWithValuesForKeys:@[@"id",@"type",@"subtype",@"manufacturer",@"name",@"bypass"]] mutableCopy];
   d[@"index"]=@(i);d[@"latencyFrames"]=@(fx.latency());d[@"latencyChanged"]=@(fx.latencyChanged());
   d[@"failures"]=@(fx.failures.load());d[@"error"]=@(fx.error.load());
   [out addObject:d];
  }
  return out;
 }
};
