#pragma once
#include <atomic>
#include <vector>

// Borrow stable effect contexts for the lifetime of the published order.
// Successful callbacks fill both output planes. No retain or release in render.
using EffectProcess=bool(*)(void*,const AudioTimeStamp*,unsigned,const float*,const float*,float*,float*,bool);
struct EffectBinding {
 void *context;
 EffectProcess process;
 bool bypass;
 unsigned latency;
};
struct RustEffects;
extern "C" {
 RustEffects *relay_effects_create(const EffectBinding*,size_t);
 void relay_effects_destroy(RustEffects*);
 void relay_effects_inherit(RustEffects*,RustEffects*);
 bool relay_effects_render(RustEffects*,const AudioTimeStamp*,unsigned,float*,float*,float*,float*,bool,unsigned*);
}

class EffectChain {
 RustEffects *plan=nullptr;
 unsigned frames=0;
 std::atomic<uint64_t> failures{0};
public:
 EffectChain()=default;
 EffectChain(const EffectChain&)=delete;
 EffectChain &operator=(const EffectChain&)=delete;
 ~EffectChain(){if(plan)relay_effects_destroy(plan);}
 unsigned latency() const noexcept{return frames;}
 bool empty() const {return !plan;}
 uint64_t errors() const {return failures.load(std::memory_order_relaxed);}
 bool prepare(const std::vector<EffectBinding> &order){
  if(plan)return false;
  if(order.empty())return true;
  plan=relay_effects_create(order.data(),order.size());
  if(plan)for(const auto &slot:order)frames+=slot.latency;
  return plan!=nullptr;
 }
 // Publish only under exclusive graph access. The old plan is retired
 // with the staged object after leaving the claim.
 void swap(EffectChain &next) noexcept{
  if(plan&&next.plan)relay_effects_inherit(next.plan,plan);
  std::swap(plan,next.plan);
  std::swap(frames,next.frames);
 }
 void render(const AudioTimeStamp *ts,unsigned n,float *&a,float *&b,float *l,float *r,bool panic) noexcept{
  unsigned failed=0;
  if(relay_effects_render(plan,ts,n,a,b,l,r,panic,&failed)){a=l;b=r;}
  if(failed)failures.fetch_add(failed,std::memory_order_relaxed);
 }
};
