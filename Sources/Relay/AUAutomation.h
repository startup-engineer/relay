#pragma once
#include "AutomationCurve.h"

// Each track borrows one workspace serially for its source and inserts.
// Allocate only for active AU lanes. The callback sees no Foundation objects.
struct AUAutomation {
private:
 struct Workspace {
  TransportPlan plan{};
  double sampleRate=0;
  float values[blockLimit];
  AudioUnitParameterEvent events[256];
 };
 struct Lane {
  NSDictionary *target;
  UInt32 parameter;
  float base;
  AutomationCurve curve;
  std::vector<uint32_t> ticks;
  std::atomic<bool> scheduled;
  std::atomic<float> value;
  std::atomic<OSStatus> error{0};
  std::atomic<uint64_t> failures{0};

  Lane(NSDictionary *row,NSDictionary *meta,float manual):
   target(row[@"target"]),parameter([meta[@"id"] unsignedIntValue]),base(manual),
   curve(row[@"points"],[meta[@"min"] doubleValue],[meta[@"max"] doubleValue]),
   scheduled([meta[@"ramp"] boolValue]),value(manual){
   if(scheduled)for(NSDictionary *p in row[@"points"])ticks.push_back([p[@"tick"] unsignedIntValue]);
  }

  // Split scheduled ramps at every point and loop wrap. Never interpolate
  // through a hold jump. Rust supplies the exact first and last sample values.
  unsigned events(Workspace &work,unsigned n)const noexcept {
   BeatClock clock{work.sampleRate,double(work.plan.block.bpm)};
   unsigned count=0;
   work.plan.read(n,[&](uint64_t frame,unsigned offset,unsigned length){
    auto next=std::upper_bound(ticks.begin(),ticks.end(),frame,
      [&](uint64_t f,uint32_t tick){return f<clock.frame(tick);});
    while(length&&count<std::size(work.events)){
     unsigned size=length;
     if(next!=ticks.end()){
      size=unsigned(std::min<uint64_t>(length,clock.frame(*next)-frame));
      ++next;
     }
     auto &event=work.events[count++];
     event={};
     event.parameter=parameter;
     float first=work.values[offset],last=work.values[offset+size-1];
     if(first==last){
      event.eventType=kParameterEvent_Immediate;
      event.eventValues.immediate={offset,first};
     }else{
      event.eventType=kParameterEvent_Ramped;
      event.eventValues.ramp={SInt32(offset),size-1,first,last};
     }
     frame+=size;offset+=size;length-=size;
    }
    if(length)count=std::size(work.events)+1;
   });
   return count;
  }
  void render(AudioUnit unit,Workspace &work,unsigned n) noexcept {
   bool ramp=scheduled.load(std::memory_order_relaxed);
   curve.render(work.plan,work.sampleRate,ramp?n:1,work.values);
   if(ramp){
    unsigned count=events(work,n);
    auto status=count<=std::size(work.events)?AudioUnitScheduleParameters(unit,work.events,count):kAudioUnitErr_TooManyFramesToProcess;
    if(!status){
     value.store(work.values[n-1],std::memory_order_relaxed);
     return;
    }
    // A plug-in can advertise ramps and still refuse the scheduling call.
    // Remember the failure and use one immediate write per block thereafter.
    scheduled.store(false,std::memory_order_relaxed);
    error.store(status,std::memory_order_relaxed);
    failures.fetch_add(1,std::memory_order_relaxed);
   }
   float first=work.values[0];
   auto status=AudioUnitSetParameter(unit,parameter,kAudioUnitScope_Global,0,first,0);
   if(status){
    error.store(status,std::memory_order_relaxed);
    failures.fetch_add(1,std::memory_order_relaxed);
   }else value.store(first,std::memory_order_relaxed);
  }
 };
 struct Group final:Instrument::Automation {
  Instrument *au;
  Workspace *work;
  std::vector<std::unique_ptr<Lane>> lanes;
  Group(Instrument &unit,Workspace *scratch):au(&unit),work(scratch){}
  void render(unsigned n) noexcept override {
   if(!n||n>blockLimit||!work->sampleRate)return;
   for(auto &lane:lanes)lane->render(au->unit,*work,n);
  }
 };
 struct Removed {AudioUnit unit;UInt32 parameter;float base;};
 std::vector<Removed> removed;
 std::vector<std::unique_ptr<Group>> groups;
 std::unique_ptr<Workspace> work;
 Group *source=nullptr;

 const Lane *find(NSDictionary *target)const{
  for(auto &group:groups)for(auto &lane:group->lanes)
   if([lane->target isEqual:target])return lane.get();
  return nullptr;
 }
 Group &bind(Instrument &au){
  for(auto &group:groups)if(group->au==&au)return *group;
  if(!work)work=std::make_unique<Workspace>();
  groups.push_back(std::make_unique<Group>(au,work.get()));
  return *groups.back();
 }
public:
 void prepare(NSArray *rows,Instrument &instrument,const EffectRack &rack,const AUAutomation &previous){
  for(NSDictionary *row in rows){
   NSDictionary *target=row[@"target"];
   NSString *kind=target[@"kind"];
   if(![kind isEqual:@"instrument"]&&![kind isEqual:@"insert"])continue;
   if(row[@"enabled"]&&![row[@"enabled"] boolValue])continue;
   auto &au=[kind isEqual:@"insert"]?rack.at(target[@"device"]).au:instrument;
   require(au.unit&&!au.direct,@"Expected an installed Audio Unit");
   UInt32 parameter=[target[@"parameter"] unsignedIntValue];
   auto meta=au.writableParam(parameter);
   require([meta[@"automatable"] boolValue],@"Parameter cannot be automated safely");
   if([meta[@"discrete"] boolValue])for(NSDictionary *point in row[@"points"]){
    double value=[point[@"value"] doubleValue];
    require([point[@"shape"] isEqual:@"hold"]&&std::trunc(value)==value,@"Stepped AU control requires whole-number hold points");
   }
   const auto *prior=previous.find(target);
   float base=prior?prior->base:au.get(parameter);
   Instrument::validateParam(meta,base);
   auto &group=bind(au);
   if(&au==&instrument)source=&group;
   group.bases.emplace_back(parameter,base);
   group.lanes.push_back(std::make_unique<Lane>(row,meta,base));
  }
  for(auto &group:previous.groups)for(auto &lane:group->lanes)
   if(!find(lane->target))removed.push_back({group->au->unit,lane->parameter,lane->base});
 }

 // Exclusive publication only. No AU calls, Objective-C retains or frees.
 void swap(AUAutomation &next) noexcept {
  for(auto &group:groups)group->au->automation=nullptr;
  groups.swap(next.groups);removed.swap(next.removed);work.swap(next.work);
  std::swap(source,next.source);
  for(auto &group:groups)group->au->automation=group.get();
 }

 // Control thread after the swap. These units no longer schedule this lane.
 OSStatus restoreRemoved() noexcept {
  OSStatus failure=noErr;
  for(auto old:removed){
   auto status=AudioUnitSetParameter(old.unit,old.parameter,kAudioUnitScope_Global,0,old.base,0);
   if(status)failure=status;
  }
  removed.clear();
  return failure;
 }
 NSDictionary *status(NSDictionary *target)const{
  const Lane *lane=find(target);
  if(!lane)return nil;
  return @{@"mode":lane->scheduled.load()?@"scheduled":@"block",
           @"lastError":@(lane->error.load()),@"failures":@(lane->failures.load()),
           @"base":@(lane->base),@"value":@(lane->value.load())};
 }
 // The instrument renders first. Each effect consumes this same clock at
 // its own render boundary after panic reset and latency checks.
 void process(const Transport::Plan &plan,double sampleRate,unsigned n) noexcept {
  if(!work)return;
  work->plan=plan;work->sampleRate=sampleRate;
  if(source)source->render(n);
 }
};
