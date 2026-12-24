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
#ifdef RELAY_RUST
#include "LiveMix.h"
#endif
struct MixChannel {
 std::atomic<float> gain{0.6f}, pan{0}, peak{0};
 MeterPeak meters[2];
 std::atomic<bool> mute{false}, solo{false};
 void sum(const float *l,const float *r,float *left,float *right,size_t n,bool anySolo){
  float g=(mute.load()||(anySolo&&!solo.load()))?0:gain.load(),p=pan.load();
#ifdef RELAY_RUST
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

// Rows are immutable snapshots. All writes pass through the document before
// the engine publishes the corresponding render controls.
@interface RelayProject : NSObject
@property(nonatomic,readonly) NSArray<NSDictionary *> *tracks;
@property(nonatomic) unsigned bpm;
@property(nonatomic,copy) NSString *selected;
-(NSInteger)selectedIndex;
+(NSDictionary *)newTrack:(NSString *)source kind:(NSString *)kind;
-(NSDictionary *)add:(NSString *)source kind:(NSString *)kind;
-(BOOL)append:(NSDictionary*)row;
-(BOOL)update:(unsigned)i values:(NSDictionary*)values;
-(void)move:(unsigned)from to:(unsigned)to;
-(void)remove:(unsigned)i;
-(NSDictionary *)document;
+(instancetype)read:(NSDictionary *)doc;
@end

static bool validRow(NSDictionary *t){
 if(![t isKindOfClass:NSDictionary.class])return false;
 for(NSString *k in @[@"id",@"source",@"name",@"kind"])
  if(![t[k] isKindOfClass:NSString.class]||![t[k] length])return false;
 bool sample=[t[@"kind"] isEqual:@"sample"];
 if(!sample&&![t[@"kind"] isEqual:@"instrument"])return false;
 for(NSString *k in @[@"gain",@"pan",@"mute",@"solo"]){
  if(![t[k] isKindOfClass:NSNumber.class])return false;
  double v=[t[k] doubleValue];
  if(!std::isfinite(v)||v<([k isEqual:@"pan"]?-1:0)||v>1)return false;
 }
 if(sample){
  for(NSString *k in @[@"choke",@"loopEnabled"])
   if(t[k]&&![t[k] isKindOfClass:NSNumber.class])return false;
  if(NSArray *cuts=t[@"cuts"]){
   if(![cuts isKindOfClass:NSArray.class]||cuts.count<2||cuts.count>33||
      !integerIn(t[@"rootKey"],0,129-unsigned(cuts.count)))return false;
   double last=-1;
   for(NSNumber *x in cuts){
    if(![x isKindOfClass:NSNumber.class]||clipFlag(x)||!(x.doubleValue>last))return false;
    last=x.doubleValue;
   }
   if([cuts.firstObject doubleValue]!=0||last!=1)return false;
  }
 }
 Clip clip;
 return !t[@"clip"]||decodeClip(t[@"clip"],clip);
}

@implementation RelayProject
-(instancetype)init {
 if((self=[super init])){_bpm=120;_tracks=@[];_selected=@"";}
 return self;
}
-(NSInteger)selectedIndex{
 NSInteger index=0;
 for(NSDictionary *row in _tracks){
  if([row[@"id"] isEqual:self.selected])return index;
  ++index;
 }
 return NSNotFound;
}
+(NSDictionary *)newTrack:(NSString *)source kind:(NSString *)kind{
 return @{@"id":NSUUID.UUID.UUIDString,@"kind":kind,@"source":source,@"name":source.lastPathComponent,
          @"gain":@0.6,@"pan":@0,@"mute":@NO,@"solo":@NO};
}
-(NSDictionary *)add:(NSString *)source kind:(NSString *)kind{
 NSDictionary *row=[RelayProject newTrack:source kind:kind];
 return [self append:row]?_tracks.lastObject:nil;
}
-(BOOL)append:(NSDictionary*)row{
 if(_tracks.count>=32||!validRow(row)||[[_tracks valueForKey:@"id"] containsObject:row[@"id"]])return NO;
 // Freeze nested containers as well as the row (including imported AU state).
 row=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)row,kCFPropertyListImmutable));
 if(!row)return NO;
 _tracks=[_tracks arrayByAddingObject:row];
 self.selected=row[@"id"];
 return YES;
}
-(BOOL)update:(unsigned)i values:(NSDictionary*)values{
 if(i>=_tracks.count||values[@"id"]||values[@"kind"]||values[@"source"])return NO;
 NSMutableDictionary *row=[_tracks[i] mutableCopy];
 for(NSString *key in values){
  if(values[key]==NSNull.null){[row removeObjectForKey:key];continue;}
  id value=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)values[key],kCFPropertyListImmutable));
  if(!value)return NO;
  row[key]=value;
 }
 if(!validRow(row))return NO;
 NSMutableArray *next=[_tracks mutableCopy];next[i]=[row copy];_tracks=[next copy];
 return YES;
}
-(void)move:(unsigned)from to:(unsigned)to{
 NSMutableArray *next=[_tracks mutableCopy];
 NSDictionary *row=next[from];[next removeObjectAtIndex:from];[next insertObject:row atIndex:to];
 _tracks=[next copy];
}
-(void)remove:(unsigned)i{
 NSMutableArray *next=[_tracks mutableCopy];
 BOOL selected=[self.selected isEqual:next[i][@"id"]];
 [next removeObjectAtIndex:i];_tracks=[next copy];
 if(selected)self.selected=_tracks.firstObject[@"id"]?:@"";
}
-(NSDictionary *)document {
 return @{@"version":@2,@"bpm":@(self.bpm),@"tracks":_tracks,@"selected":self.selected};
}
+(instancetype)read:(NSDictionary *)doc {
 if(![doc isKindOfClass:NSDictionary.class]||!integerIn(doc[@"version"],1,2)||
    ![doc[@"tracks"] isKindOfClass:NSArray.class]||[doc[@"tracks"] count]>32)return nil;
 RelayProject *p=[self new];
 if([doc[@"version"] intValue]==2){
  if(!integerIn(doc[@"bpm"],30,300))return nil;
  p.bpm=[doc[@"bpm"] unsignedIntValue];
 }
 for(NSDictionary *t in doc[@"tracks"])if(![p append:t])return nil;
 if(p.tracks.count?![[p.tracks valueForKey:@"id"] containsObject:doc[@"selected"]]:![@"" isEqual:doc[@"selected"]])return nil;
 p.selected=doc[@"selected"];return p;
}
@end
