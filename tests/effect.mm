// System effects in a private graph, with no hardware or Relay session.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include "../Sources/Relay/Effect.h"
#include <cassert>

int main(){@autoreleasepool{
 auto catalog=effectCatalog();
 NSDictionary *delay=nil;
 for(NSDictionary *row in catalog){
  assert([row[@"type"] unsignedIntValue]==kAudioUnitType_Effect&&[row[@"name"] length]);
  if([row[@"subtype"] unsignedIntValue]==kAudioUnitSubType_Delay&&
     [row[@"manufacturer"] unsignedIntValue]==kAudioUnitManufacturer_Apple)delay=row;
 }
 if(!delay){puts("SKIP: Apple Delay unavailable for effect integration");return 0;}
 NSMutableDictionary *device=[delay mutableCopy];
 device[@"id"]=NSUUID.UUID.UUIDString;device[@"bypass"]=@NO;
 Effect first(device,48000);
 assert(!first.latency()&&!first.latencyChanged()&&first.tailSeconds()>=0);
 first.au.setParam(kDelayParam_WetDryMix,100);
 first.au.setParam(kDelayParam_DelayTime,.01f);
 first.au.setParam(kDelayParam_Feedback,0);
 first.au.edits[@(kDelayParam_WetDryMix).stringValue]=@YES;
 auto saved=first.snapshot();
 assert([saved[@"id"] isEqual:device[@"id"]]);
 Effect fx(saved,48000);
 assert(fx.au.get(kDelayParam_WetDryMix)==100);
 assert(std::abs(fx.au.get(kDelayParam_DelayTime)-.01f)<.00001);
 float l[blockLimit]{},r[blockLimit]{},a[blockLimit]{},b[blockLimit]{};
 auto process=[&](unsigned n,bool reset=false){
  bool ok=Effect::process(&fx,nullptr,n,l,r,a,b,reset);
  if(!ok)printf("error %d latencyChanged %d\n",fx.error.load(),fx.latencyChanged());
  assert(ok);
  float peak=0;
  for(unsigned i=0;i<n;++i){
   assert(std::isfinite(a[i])&&b[i]==0);
   peak=std::max(peak,fabs(a[i]));
  }
  return peak;
 };
 l[0]=1;
 assert(process(255)==0&&l[0]==1);
 l[0]=0;
 assert(process(512)>.1);
 l[0]=1;process(128);
 l[0]=0;
 assert(process(blockLimit,true)==0);
 assert(!Effect::process(&fx,nullptr,blockLimit+1,l,r,a,b,false)&&fx.failures==1);
 assert(process(1)==0&&fx.error==0);
 puts("PASS: Apple delay discovery, exact recall, stereo isolation, silent tails, panic and frame bounds");
}}
