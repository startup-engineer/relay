#pragma once
#import "ClipDocument.h"
#import <Foundation/Foundation.h>
#include <atomic>
#include <algorithm>
#include <cmath>

// One render producer, one UI consumer. The consumer only ever writes zero.
// A failed comparison means it just drained the previous peak.
struct MeterPeak {
 static_assert(std::atomic<float>::is_always_lock_free);
 std::atomic<float> value{0};
 void publish(float next){
  float old=value.load(std::memory_order_relaxed);
  if(next>old&&!value.compare_exchange_strong(old,next,std::memory_order_relaxed))
   value.store(next,std::memory_order_relaxed);
 }
 float drain(){return value.exchange(0,std::memory_order_relaxed);}
};

// Only the main thread owns project documents. The renderer sees MixChannel instead.
#ifdef RELAY_RUST_AUDIO
#include "LiveMix.h"
#endif
struct MixChannel {
 std::atomic<float> gain{0.6f}, pan{0}, peak{0};
 MeterPeak meters[2];
 std::atomic<bool> mute{false}, solo{false};
 void sum(const float *l,const float *r,float *left,float *right,size_t n,bool anySolo){
  float g=(mute.load()||(anySolo&&!solo.load()))?0:gain.load(),p=pan.load();
#ifdef RELAY_RUST_AUDIO
  const auto [highL,highR]=relay_sum(l,r,left,right,n,g,p);
#else
  float gl=g*(1-std::max(0.f,p)),gr=g*(1+std::min(0.f,p)),highL=0,highR=0;
  for(size_t i=0;i<n;i++){
   float a=l[i]*gl,b=r[i]*gr;
   left[i]+=a;right[i]+=b;
   highL=std::max(highL,std::abs(a));highR=std::max(highR,std::abs(b));
  }
#endif
  peak.store(std::max(highL,highR));
  meters[0].publish(highL);meters[1].publish(highR);
 }
};

@interface RelayProject : NSObject
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *tracks;
@property(nonatomic) unsigned bpm;
@property(nonatomic,copy) NSString *selected;
-(NSMutableDictionary *)add:(NSString *)source kind:(NSString *)kind;
-(NSDictionary *)document;
+(instancetype)read:(NSDictionary *)doc;
@end

@implementation RelayProject
-(instancetype)init {
 if((self=[super init])){_bpm=120;_tracks=[NSMutableArray array];_selected=@"";}
 return self;
}
-(NSMutableDictionary *)add:(NSString *)source kind:(NSString *)kind {
 NSString *key=NSUUID.UUID.UUIDString;
 NSMutableDictionary *t=[@{@"id":key,@"kind":kind,@"source":source,
  @"name":source.lastPathComponent,@"gain":@0.6,@"pan":@0,@"mute":@NO,@"solo":@NO} mutableCopy];
 [_tracks addObject:t];self.selected=key;return t;
}
-(NSDictionary *)document {
 return @{@"version":@2,@"bpm":@(_bpm),@"tracks":[[NSArray alloc]initWithArray:_tracks copyItems:YES],@"selected":_selected};
}
+(instancetype)read:(NSDictionary *)doc {
 if(![doc isKindOfClass:NSDictionary.class]||!integerIn(doc[@"version"],1,2)||
    ![doc[@"tracks"] isKindOfClass:NSArray.class]||[doc[@"tracks"] count]>32)return nil;
 RelayProject *p=[self new];NSMutableSet *keys=[NSMutableSet set];
 if([doc[@"version"] intValue]==2){
  if(!integerIn(doc[@"bpm"],30,300))return nil;
  p.bpm=[doc[@"bpm"] unsignedIntValue];
 }
 for(NSDictionary *t in doc[@"tracks"]){
  if(![t isKindOfClass:NSDictionary.class])return nil;
  for(NSString *k in @[@"id",@"source",@"name",@"kind"])
   if(![t[k] isKindOfClass:NSString.class]||![t[k] length])return nil;
  if(!([t[@"kind"] isEqual:@"instrument"]||[t[@"kind"] isEqual:@"sample"])||
     [keys containsObject:t[@"id"]])return nil;
  for(NSString *k in @[@"gain",@"pan",@"mute",@"solo"]){
   if(![t[k] isKindOfClass:NSNumber.class])return nil;
   double v=[t[k] doubleValue];
   if(!std::isfinite(v)||v<([k isEqual:@"pan"]?-1:0)||v>1)return nil;
  }
  Clip clip;
  if(t[@"clip"]&&!decodeClip(t[@"clip"],clip))return nil;
  [keys addObject:t[@"id"]];[p.tracks addObject:[t mutableCopy]];
 }
 if(![keys containsObject:doc[@"selected"]]&&!(keys.count==0&&[@"" isEqual:doc[@"selected"]]))return nil;
 p.selected=doc[@"selected"];return p;
}
@end
