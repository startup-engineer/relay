#pragma once
#include "Transport.h"
#import <Foundation/Foundation.h>
#include <memory>
#include <vector>

struct RustAutomationCurve;
struct AutomationEvent { uint32_t tick; bool hold; double value; };
static_assert(sizeof(AutomationEvent)==16);
extern "C" {
 RustAutomationCurve *relay_curve_create(const AutomationEvent *,size_t,double,double);
 void relay_curve_render(const RustAutomationCurve *,TransportPlan,double,size_t,float *);
 void relay_curve_destroy(RustAutomationCurve *);
}

// Construct only from validated document points. The renderer borrows the
// immutable Rust allocation and writes to caller-owned scratch.
class AutomationCurve {
 struct Delete { void operator()(RustAutomationCurve *c) const {relay_curve_destroy(c);} };
 std::unique_ptr<RustAutomationCurve,Delete> curve;
public:
 AutomationCurve()=default;
 AutomationCurve(NSArray *points,double min,double max){
  std::vector<AutomationEvent> events;
  events.reserve(points.count);
  for(NSDictionary *p in points)
   events.push_back({[p[@"tick"] unsignedIntValue],bool([p[@"shape"] isEqual:@"hold"]),[p[@"value"] doubleValue]});
  curve.reset(relay_curve_create(events.data(),events.size(),min,max));
  if(!curve)[NSException raise:NSInvalidArgumentException format:@"Invalid automation points or range"];
 }
 const RustAutomationCurve *get() const noexcept{return curve.get();}
 void render(const Transport::Plan &plan,double rate,unsigned n,float *out) const noexcept{
  relay_curve_render(get(),plan,rate,n,out);
 }
};
