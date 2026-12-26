#pragma once
#import "ClipDocument.h"
#include "MediaLimits.h"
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
#include "LiveMix.h"
#include "ProjectBridge.h"
#include "AutomationDocument.h"
struct MixChannel {
 std::atomic<float> gain{0.6f}, pan{0}, peak{0};
 MeterPeak meters[2];
 std::atomic<bool> mute{false}, solo{false};
 void sum(const float *l,const float *r,float *left,float *right,size_t n,bool anySolo){
  float g=(mute.load()||(anySolo&&!solo.load()))?0:gain.load(),p=pan.load();
  const auto [highL,highR]=relay_sum(l,r,left,right,n,g,p);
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
-(BOOL)update:(unsigned)i values:(NSDictionary*)values preparedClip:(PreparedClip*)out;
-(void)move:(unsigned)from to:(unsigned)to;
-(void)remove:(unsigned)i;
-(NSNumber *)formatVersion;
-(RelayProject *)draft;
-(NSDictionary *)document;
+(instancetype)read:(NSDictionary *)doc;
@end

static bool validRow(NSDictionary *t,Clip &schedule,bool keepClip=false,bool keepRegions=false){
 if(![t isKindOfClass:NSDictionary.class])return false;
 for(NSString *k in @[@"id",@"source",@"name",@"kind"])
  if(![t[k] isKindOfClass:NSString.class]||![t[k] length])return false;
 for(NSString *key in @[@"color",@"clipColor"])if(t[key]&&!TrackColors::valid(t[key]))return false;
 bool sample=[t[@"kind"] isEqual:@"sample"];
 bool bus=[t[@"kind"] isEqual:@"return"];
 bool midi=[t[@"kind"] isEqual:@"midi"];
 if(midi&&(![t[@"source"] isEqual:@"relay:midi"]||t[@"state"]||t[@"overrides"]||
           t[@"loopEnabled"]||t[@"cuts"]||t[@"choke"]||t[@"rootKey"]))return false;
 if(!sample&&!bus&&!midi&&![t[@"kind"] isEqual:@"instrument"])return false;
 if(bus&&(t[@"clip"]||t[@"cuts"]||t[@"loopEnabled"]||t[@"state"]||t[@"overrides"]))return false;
 NSDictionary *sends=t[@"sends"];
 if(sends&&(![sends isKindOfClass:NSDictionary.class]||sends.count>32))return false;
 for(NSString *target in sends){
  NSNumber *gain=sends[target];
  if(![target isKindOfClass:NSString.class]||!target.length||[target isEqual:t[@"id"]]||
     ![gain isKindOfClass:NSNumber.class]||clipFlag(gain)||!(gain.doubleValue>0&&gain.doubleValue<=1))return false;
 }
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
  if([t[@"source"] isEqual:@"relay:audio"]){
   if([t[@"loopEnabled"] boolValue]||t[@"cuts"]||t[@"clip"])return false;
   for(NSDictionary *region in t[@"regions"])if(!region[@"source"])return false;
  }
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
 // commitRow passes these events to the Rust document for validation.
 return decodeClip(t[@"clip"],schedule,false);
}

@implementation RelayProject {
 RustProject *_core;
}
-(instancetype)initWithCore:(RustProject *)core {
 if((self=[super init])){
  _tracks=@[];
  _core=core;
 }
 return self;
}
-(instancetype)init{return [self initWithCore:relay_project_create()];}
-(RelayProject *)draft {
 RelayProject *next=[[RelayProject alloc] initWithCore:relay_project_clone(_core)];
 next->_tracks=_tracks;
 next.arrangement=self.arrangement;
 return next;
}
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
-(void)setBpm:(unsigned)bpm{
 if(bpm<30||bpm>300)[NSException raise:NSInvalidArgumentException format:@"Invalid tempo"];
 relay_project_set_tempo(_core,bpm);
}
-(void)setSelected:(NSString*)key{
 if(!_tracks.count&&[key isEqual:@""])return;
 NSUInteger i=[[_tracks valueForKey:@"id"] indexOfObject:key];
 if(i==NSNotFound)[NSException raise:NSInvalidArgumentException format:@"Unknown track"];
 relay_project_select(_core,i);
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
 if(_tracks.count>=32||!validRow(row,schedule)||!Automation::validLanes(row)||[[_tracks valueForKey:@"id"] containsObject:row[@"id"]])return NO;
 // Freeze nested containers as well as the row (including imported AU state).
 row=CFBridgingRelease(CFPropertyListCreateDeepCopy(nullptr,(__bridge CFPropertyListRef)row,kCFPropertyListImmutable));
 if(!row)return NO;
 if(!commitRow(_core,_tracks.count,row,schedule))return NO;
 _tracks=[_tracks arrayByAddingObject:row];
 return YES;
}
-(BOOL)update:(unsigned)i values:(NSDictionary*)values{
 return [self update:i values:values preparedClip:nullptr];
}
-(BOOL)update:(unsigned)i values:(NSDictionary*)values preparedClip:(PreparedClip*)out{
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
 if((values[@"automation"]||values[@"inserts"])&&!Automation::validLanes(row))return NO;
 if(!commitRow(_core,i,row,schedule,keepClip,keepClip?nullptr:out))return NO;
 NSDictionary *edited=[row copy];
 NSMutableArray *next=[_tracks mutableCopy];next[i]=edited;_tracks=[next copy];
 return YES;
}
-(void)move:(unsigned)from to:(unsigned)to{
 NSMutableArray *next=[_tracks mutableCopy];
 NSDictionary *row=next[from];[next removeObjectAtIndex:from];[next insertObject:row atIndex:to];
 if(!relay_project_move(_core,from,to))[NSException raise:NSInvalidArgumentException format:@"Invalid move"];
 _tracks=[next copy];
}
-(void)remove:(unsigned)i{
 NSMutableArray *next=[_tracks mutableCopy];
 [next removeObjectAtIndex:i];
 if(!relay_project_remove(_core,i))[NSException raise:NSInvalidArgumentException format:@"Invalid removal"];
 _tracks=[next copy];
}
-(NSNumber *)minimumVersion{
 for(NSDictionary *track in _tracks)if([track[@"kind"] isEqual:@"midi"])return @10;
 for(NSDictionary *track in _tracks){
  for(NSDictionary *part in track[@"clip"][@"placements"])if(part[@"durationTicks"])return @9;
  for(NSDictionary *region in track[@"regions"])if(region[@"repeatFrames"])return @9;
 }
 for(NSDictionary *track in _tracks)for(NSDictionary *r in track[@"regions"])if(r[@"warp"])return @7;
 for(NSDictionary *track in _tracks)if(track[@"automation"])return @6;
 for(NSDictionary *track in _tracks)if(track[@"inserts"]||track[@"sends"]||[track[@"kind"] isEqual:@"return"])return @5;
 for(NSDictionary *track in _tracks){
  if(track[@"clip"][@"placements"])return @4;
  for(NSDictionary *region in track[@"regions"])if(region[@"source"])return @4;
 }
 return self.arrangement?@3:@2;
}
-(NSNumber *)formatVersion{return @(std::max(self.arrangement?8:2,[[self minimumVersion] intValue]));}
-(NSDictionary *)document {
 NSMutableDictionary *doc=[@{@"version":self.formatVersion,@"bpm":@(self.bpm),@"tracks":_tracks,@"selected":self.selected} mutableCopy];
 if(self.arrangement)doc[@"arrangement"]=self.arrangement;
 return [doc copy];
}
+(instancetype)read:(NSDictionary *)doc {
 if(![doc isKindOfClass:NSDictionary.class]||!integerIn(doc[@"version"],1,10)||
    ![doc[@"tracks"] isKindOfClass:NSArray.class]||[doc[@"tracks"] count]>32)return nil;
 RelayProject *p=[self new];
 if([doc[@"version"] intValue]==3||([doc[@"version"] intValue]>=4&&doc[@"arrangement"])){
  if(![doc[@"arrangement"] isKindOfClass:NSDictionary.class])return nil;
  NSDictionary *header=doc[@"arrangement"];
  NSNumber *hz=header[@"sampleRate"];
  if(!integerIn(hz,8000,192000))return nil;
  // v3–7 stored a cycle length. Keep the authored pass, never virtual copies.
  if([doc[@"version"] intValue]<8){
   if(!integerIn(header[@"loopFrames"],1,hz.unsignedIntValue*MediaLimits::arrangementSeconds))return nil;
  }else if(header[@"loopFrames"])return nil;
  p.arrangement=@{@"sampleRate":hz};
 }else if(doc[@"arrangement"])return nil;
 if([doc[@"version"] intValue]>=2){
  if(!integerIn(doc[@"bpm"],30,300))return nil;
  p.bpm=[doc[@"bpm"] unsignedIntValue];
 }
 for(NSDictionary *source in doc[@"tracks"]){
  if(![source isKindOfClass:NSDictionary.class])return nil;
  NSDictionary *t=source,*clip=t[@"clip"];
  if(clip&&![clip isKindOfClass:NSDictionary.class])return nil;
  if([doc[@"version"] intValue]<9&&clipFlag(clip[@"loop"])&&[clip[@"loop"] boolValue]){
   NSMutableDictionary *lane=[clip mutableCopy],*row=[t mutableCopy];
   lane[@"loop"]=@NO;row[@"clip"]=lane;t=row;
  }
  if(![p append:t]||(t[@"regions"]&&!p.arrangement))return nil;
 }
 if(!Automation::validRouting(p.tracks))return nil;
 if([[p minimumVersion] intValue]>=4&&[doc[@"version"] intValue]<[[p minimumVersion] intValue])return nil;
 if(p.tracks.count?![[p.tracks valueForKey:@"id"] containsObject:doc[@"selected"]]:![@"" isEqual:doc[@"selected"]])return nil;
 p.selected=doc[@"selected"];return p;
}
@end
