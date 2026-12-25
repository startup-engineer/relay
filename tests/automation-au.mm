// Exercise real AU parameter writes and state restoration without a host.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>

int main(){@autoreleasepool{
 NSMutableDictionary *device=nil;
 for(NSDictionary *row in effectCatalog())
  if([row[@"subtype"] unsignedIntValue]==kAudioUnitSubType_Delay&&
     [row[@"manufacturer"] unsignedIntValue]==kAudioUnitManufacturer_Apple)
   device=[row mutableCopy];
 if(!device){puts("SKIP: Apple Delay unavailable for AU automation integration");return 0;}
 device[@"id"]=NSUUID.UUID.UUIDString;device[@"bypass"]=@NO;
 Instrument source;
 EffectRack rack;
 rack.devices.push_back(std::make_shared<Effect>(device,48000));
 auto &fx=*rack.devices.front();
 auto &au=fx.au;
 au.setParam(kDelayParam_WetDryMix,75);
 au.setParam(kDelayParam_Feedback,30);
 NSString *wet=@(kDelayParam_WetDryMix).stringValue,*feedback=@(kDelayParam_Feedback).stringValue;
 au.edits[wet]=@YES;
 AUAutomation active;
 auto publish=[&](NSArray *rows){
  AUAutomation next;
  next.prepare(rows,source,rack,active);
  active.swap(next);
  assert(active.restoreRemoved()==noErr);
 };
 auto lane=[&](UInt32 parameter){
  return @{@"target":@{@"kind":@"insert",@"device":device[@"id"],@"parameter":@(parameter)},
           @"points":@[@{@"tick":@0,@"shape":@"hold",@"value":@0},
                       @{@"tick":@960,@"shape":@"hold",@"value":@(parameter==kDelayParam_Feedback?20:100)}]};
 };
 auto mix=lane(kDelayParam_WetDryMix);
 NSDictionary *target=mix[@"target"];
 auto lanes=@[mix,lane(kDelayParam_Feedback)];
 publish(lanes);
 auto process=[&](uint64_t start){
  active.process({{start,true,false,120},0,0,false},48000,128);
  float l[128]={1},r[128]{},a[128]{},b[128]{};
  assert(Effect::process(&fx,nullptr,128,l,r,a,b,true));
  return a[0];
 };
 assert(process(0)>.9f);
 assert(process(24000)==0);
 assert([active.status(target)[@"value"] floatValue]==100);
 publish(lanes);
 assert([active.status(target)[@"base"] floatValue]==75);
 process(0);
 auto saved=fx.snapshot();
 assert([saved[@"overrides"][wet] isEqual:@75]&&!saved[@"overrides"][feedback]);
 assert([saved[@"automationDefaults"][feedback] isEqual:@30]);
 Effect restored(saved,48000);
 assert(restored.au.get(kDelayParam_WetDryMix)==75&&restored.au.get(kDelayParam_Feedback)==30);
 assert(!restored.au.edits[feedback]&&!restored.snapshot()[@"automationDefaults"]);
 publish(@[]);
 assert(!au.automation&&!active.status(target));
 assert(au.get(kDelayParam_WetDryMix)==75&&au.get(kDelayParam_Feedback)==30);
 puts("PASS: AU automation playback, base retention, state recall, lane removal");
}}
