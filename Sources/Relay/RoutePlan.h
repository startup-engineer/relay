#pragma once
#include <vector>
#include <utility>

// Control-only routing inputs. Use an endpoint token rather than track index
// to transfer delay history when a row moves. Rust never dereferences a track.
struct RouteNode {uint64_t id; unsigned latency; bool isReturn;};
struct RouteSend {unsigned from,to; float gain;};
#include "MixAutomation.h"
extern "C" {
 RustRoutes *relay_routes_create(const RouteNode*,size_t,const RouteSend*,size_t);
 bool relay_routes_set_gain(RustRoutes*,unsigned,unsigned,float);
 void relay_routes_inherit(RustRoutes*,RustRoutes*);
 void relay_routes_destroy(RustRoutes*);
 unsigned relay_routes_latency(const RustRoutes*);
}

class RoutePlan {
 RustRoutes *plan=nullptr;
 unsigned frames=0;
 MixAutomation automation;
public:
 RoutePlan()=default;
 RoutePlan(const RoutePlan&)=delete;
 RoutePlan &operator=(const RoutePlan&)=delete;
 RoutePlan(RoutePlan &&other) noexcept:plan(std::exchange(other.plan,nullptr)),frames(other.frames),automation(std::move(other.automation)){}
 ~RoutePlan(){if(plan)relay_routes_destroy(plan);}
 RustRoutes *get() const noexcept{return plan;}
 unsigned latency() const noexcept{return frames;}
 NSNumber *automationValue(unsigned index,NSDictionary *target) const {return automation.value(index,target);}
 void automate(unsigned index,NSDictionary *lane,unsigned destination){
  require(plan,@"Missing routing graph");
  automation.bind(plan,index,lane,destination);
 }
 bool prepare(const std::vector<RouteNode> &nodes,const std::vector<RouteSend> &sends,bool automated=false){
  if(plan||nodes.size()>32)return false;
  if(!automated&&sends.empty()&&std::none_of(nodes.begin(),nodes.end(),[](auto n){return n.latency;}))return true;
  if(nodes.empty())return false;
  plan=relay_routes_create(nodes.data(),nodes.size(),sends.data(),sends.size());
  if(plan)frames=relay_routes_latency(plan);
  return plan;
 }
 // Called only while holding exclusive render access. The staged owner
 // releases the previous plan and any retired delay lines after the swap.
 void swap(RoutePlan &next) noexcept{
  if(plan&&next.plan)relay_routes_inherit(next.plan,plan);
  std::swap(plan,next.plan);
  std::swap(frames,next.frames);
  automation.swap(next.automation);
 }
};

static RoutePlan prepareRoutes(RelayProject *project,const std::vector<RouteNode> &nodes){
 NSArray *rows=project.tracks;
 require(rows.count==nodes.size(),@"Incomplete routing graph");
 NSMutableDictionary *positions=[NSMutableDictionary dictionaryWithCapacity:rows.count];
 for(unsigned i=0;i<rows.count;i++)positions[rows[i][@"id"]]=@(i);
 std::vector<RouteSend> sends;
 struct Binding {unsigned from,to; NSDictionary *lane;};
 std::vector<Binding> lanes;
 for(unsigned i=0;i<rows.count;i++){
  NSDictionary *targets=rows[i][@"sends"];
  for(NSString *key in targets){
   NSNumber *to=positions[key];
   require(to!=nil,@"Remove sends to this return first");
   sends.push_back({i,to.unsignedIntValue,[targets[key] floatValue]});
  }
  for(NSDictionary *lane in rows[i][@"automation"]){
   NSDictionary *target=lane[@"target"];
   if(![lane[@"enabled"] boolValue]||target[@"parameter"])continue;
   unsigned to=0;
   if(NSString *key=target[@"return"]){
    require(positions[key],@"Missing automated send destination");
    to=[positions[key] unsignedIntValue];
    // Keep the edge alive at zero so ramps never mutate the render graph.
    if(!targets[key])sends.push_back({i,to,0});
   }
   lanes.push_back({i,to,lane});
  }
 }
 RoutePlan result;
 require(result.prepare(nodes,sends,!lanes.empty()),@"Check send targets, cycles and the 96000-frame latency limit");
 for(auto &b:lanes)result.automate(b.from,b.lane,b.to);
 return result;
}
