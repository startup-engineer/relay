#pragma once
#import "ClipDocument.h"
#import "TrackColors.h"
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
#include "ProjectBridge.h"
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
  publishPeaks(highL,highR);
 }
 void publishPeaks(float highL,float highR){
  peak.store(std::max(highL,highR));
  meters[0].publish(highL);meters[1].publish(highR);
 }
};

// Rows are immutable snapshots. All writes pass through the document before
// the engine publishes the corresponding render controls.
@interface RelayProject : NSObject
@property(nonatomic,readonly) NSArray<NSDictionary *> *tracks;
@property(nonatomic) unsigned bpm;
@property(nonatomic,copy) NSDictionary *arrangement;
@property(nonatomic,copy) NSString *selected;
-(NSInteger)selectedIndex;
+(NSDictionary *)newTrack:(NSString *)source kind:(NSString *)kind;
-(NSDictionary *)add:(NSString *)source kind:(NSString *)kind;
-(BOOL)append:(NSDictionary*)row;
-(BOOL)update:(unsigned)i values:(NSDictionary*)values;
-(BOOL)update:(unsigned)i values:(NSDictionary*)values preparedClip:(Clip*)out;
-(void)move:(unsigned)from to:(unsigned)to;
-(void)remove:(unsigned)i;
-(NSNumber *)formatVersion;
-(NSDictionary *)document;
+(instancetype)read:(NSDictionary *)doc;
@end

static bool validRow(NSDictionary *t,Clip &schedule,bool keepClip=false,bool keepRegions=false){
 if(![t isKindOfClass:NSDictionary.class])return false;
 for(NSString *k in @[@"id",@"source",@"name",@"kind"])
  if(![t[k] isKindOfClass:NSString.class]||![t[k] length])return false;
 for(NSString *key in @[@"color",@"clipColor"])if(t[key]&&!TrackColors::valid(t[key]))return false;
 bool sample=[t[@"kind"] isEqual:@"sample"];
 if(!sample&&![t[@"kind"] isEqual:@"instrument"])return false;
 for(NSString *k in @[@"gain",@"pan",@"mute",@"solo"]){
  if(![t[k] isKindOfClass:NSNumber.class])return false;
  double v=[t[k] doubleValue];
  if(!std::isfinite(v)||v<([k isEqual:@"pan"]?-1:0)||v>1)return false;
 }
 if(t[@"regions"]&&(!sample||![t[@"regions"] isKindOfClass:NSArray.class]||(t[@"loopEnabled"]&&![t[@"loopEnabled"] isEqual:@NO])))return false;
 if(!keepRegions&&t[@"regions"]){
  if([t[@"regions"] count]>4096)return false;
  for(NSDictionary *region in t[@"regions"])
   if(![region isKindOfClass:NSDictionary.class]||
      (region[@"source"]&&(![region[@"source"] isKindOfClass:NSString.class]||![region[@"source"] isAbsolutePath]||
                           [region[@"source"] rangeOfString:@"\0"].location!=NSNotFound))||
      (region[@"color"]&&!TrackColors::valid(region[@"color"])))return false;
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
 if(keepClip||!t[@"clip"])return true;
#ifdef RELAY_RUST
 // commitRow passes these events to the Rust document for validation.
 return decodeClip(t[@"clip"],schedule,false);
#else
 return decodeClip(t[@"clip"],schedule);
#endif
}

@implementation RelayProject {
#ifdef RELAY_RUST
 RustProject *_core;
#else
 unsigned _bpm;
 NSString *_selected;
#endif
}
-(instancetype)init {
 if((self=[super init])){
  _tracks=@[];
#ifdef RELAY_RUST
  _core=relay_project_create();
#else
  _bpm=120;_selected=@"";
#endif
 }
 return self;
}
#ifdef RELAY_RUST
-(void)dealloc{relay_project_destroy(_core);}
-(unsigned)bpm{return relay_project_tempo(_core);}
-(NSInteger)selectedIndex{
 auto i=relay_project_selected(_core);
 return i==SIZE_MAX?NSNotFound:NSInteger(i);
}
-(NSString *)selected{
 auto i=self.selectedIndex;
 return i==NSNotFound?@"":_tracks[i][@"id"];
}
#else
-(unsigned)bpm{return _bpm;}
-(NSString *)selected{return _selected;}
-(NSInteger)selectedIndex{
 NSInteger index=0;
 for(NSDictionary *row in _tracks){
  if([row[@"id"] isEqual:_selected])return index;
  ++index;
 }
 return NSNotFound;
}
#endif
-(void)setBpm:(unsigned)bpm{
 if(bpm<30||bpm>300)[NSException raise:NSInvalidArgumentException format:@"Invalid tempo"];
#ifdef RELAY_RUST
 relay_project_set_tempo(_core,bpm);
#else
 _bpm=bpm;
#endif
}
-(void)setSelected:(NSString*)key{
 if(!_tracks.count&&[key isEqual:@""])return;
 NSUInteger i=[[_tracks valueForKey:@"id"] indexOfObject:key];
 if(i==NSNotFound)[NSException raise:NSInvalidArgumentException format:@"Unknown track"];
#ifdef RELAY_RUST
 relay_project_select(_core,i);
#else
 _selected=[key copy];
#endif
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
 Clip schedule;
 if(_tracks.count>=32||!validRow(row,schedule)||[[_tracks valueForKey:@"id"] containsObject:row[@"id"]])return NO;
 // Freeze nested containers as well as the row (including imported AU state).
 row=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)row,kCFPropertyListImmutable));
 if(!row)return NO;
#ifdef RELAY_RUST
 if(!commitRow(_core,_tracks.count,row,schedule))return NO;
#else
 _selected=row[@"id"];
#endif
 _tracks=[_tracks arrayByAddingObject:row];
 return YES;
}
-(BOOL)update:(unsigned)i values:(NSDictionary*)values{
 return [self update:i values:values preparedClip:nullptr];
}
-(BOOL)update:(unsigned)i values:(NSDictionary*)values preparedClip:(Clip*)out{
 if(i>=_tracks.count||values[@"id"]||values[@"kind"]||values[@"source"])return NO;
 NSMutableDictionary *row=[_tracks[i] mutableCopy];
 for(NSString *key in values){
  if(values[key]==NSNull.null){[row removeObjectForKey:key];continue;}
  id value=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)values[key],kCFPropertyListImmutable));
  if(!value)return NO;
  row[key]=value;
 }
 // An omitted clip is unchanged. An explicit null clears it.
 bool keepClip=values[@"clip"]==nil;
 Clip schedule;
 if(!validRow(row,schedule,keepClip,!values[@"regions"]))return NO;
#ifdef RELAY_RUST
 if(!commitRow(_core,i,row,schedule,keepClip))return NO;
#endif
 if(out)*out=std::move(schedule);
 NSDictionary *edited=[row copy];
 NSMutableArray *next=[_tracks mutableCopy];next[i]=edited;_tracks=[next copy];
 return YES;
}
-(void)move:(unsigned)from to:(unsigned)to{
 NSMutableArray *next=[_tracks mutableCopy];
 NSDictionary *row=next[from];[next removeObjectAtIndex:from];[next insertObject:row atIndex:to];
#ifdef RELAY_RUST
 if(!relay_project_move(_core,from,to))[NSException raise:NSInvalidArgumentException format:@"Invalid move"];
#endif
 _tracks=[next copy];
}
-(void)remove:(unsigned)i{
 NSMutableArray *next=[_tracks mutableCopy];
 [next removeObjectAtIndex:i];
#ifdef RELAY_RUST
 if(!relay_project_remove(_core,i))[NSException raise:NSInvalidArgumentException format:@"Invalid removal"];
#else
 if([_selected isEqual:_tracks[i][@"id"]])_selected=next.firstObject[@"id"]?:@"";
#endif
 _tracks=[next copy];
}
-(NSNumber *)formatVersion{
 for(NSDictionary *track in _tracks){
  if(track[@"clip"][@"placements"])return @4;
  for(NSDictionary *region in track[@"regions"])if(region[@"source"])return @4;
 }
 return self.arrangement?@3:@2;
}
-(NSDictionary *)document {
 NSMutableDictionary *doc=[@{@"version":self.formatVersion,@"bpm":@(self.bpm),@"tracks":_tracks,@"selected":self.selected} mutableCopy];
 if(self.arrangement)doc[@"arrangement"]=self.arrangement;
 return [doc copy];
}
+(instancetype)read:(NSDictionary *)doc {
 if(![doc isKindOfClass:NSDictionary.class]||!integerIn(doc[@"version"],1,4)||
    ![doc[@"tracks"] isKindOfClass:NSArray.class]||[doc[@"tracks"] count]>32)return nil;
 RelayProject *p=[self new];
 if([doc[@"version"] intValue]==3||([doc[@"version"] intValue]==4&&doc[@"arrangement"])){
  if(![doc[@"arrangement"] isKindOfClass:NSDictionary.class])return nil;
  p.arrangement=doc[@"arrangement"];
 }else if(doc[@"arrangement"])return nil;
 if([doc[@"version"] intValue]>=2){
  if(!integerIn(doc[@"bpm"],30,300))return nil;
  p.bpm=[doc[@"bpm"] unsignedIntValue];
 }
 for(NSDictionary *t in doc[@"tracks"])if(![p append:t]||(t[@"regions"]&&!p.arrangement))return nil;
 if([doc[@"version"] intValue]<4&&[p.formatVersion intValue]==4)return nil;
 if(p.tracks.count?![[p.tracks valueForKey:@"id"] containsObject:doc[@"selected"]]:![@"" isEqual:doc[@"selected"]])return nil;
 p.selected=doc[@"selected"];return p;
}
@end
