#import <Foundation/Foundation.h>
#include <atomic>
#include <algorithm>
#include <cmath>

// Only the main thread owns project documents. The renderer sees MixChannel instead.
struct MixChannel {
 std::atomic<float> gain{0.6f}, pan{0}, peak{0};
 std::atomic<bool> mute{false}, solo{false};
 void sum(const float *l,const float *r,float *left,float *right,size_t n,bool anySolo){
  float g=(mute.load()||(anySolo&&!solo.load()))?0:gain.load(),p=pan.load();
  float gl=g*(1-std::max(0.f,p)),gr=g*(1+std::min(0.f,p)),high=0;
  for(size_t i=0;i<n;i++){
   float a=l[i]*gl,b=r[i]*gr;
   left[i]+=a;right[i]+=b;
   high=std::max(high,std::max(std::abs(a),std::abs(b)));
  }
  peak.store(high);
 }
};

@interface RelayProject : NSObject
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *tracks;
@property(nonatomic,copy) NSString *selected;
-(NSMutableDictionary *)add:(NSString *)source kind:(NSString *)kind;
-(NSDictionary *)document;
+(instancetype)read:(NSDictionary *)doc;
@end

@implementation RelayProject
-(instancetype)init {
 if((self=[super init])){_tracks=[NSMutableArray array];_selected=@"";}
 return self;
}
-(NSMutableDictionary *)add:(NSString *)source kind:(NSString *)kind {
 NSString *key=NSUUID.UUID.UUIDString;
 NSMutableDictionary *t=[@{@"id":key,@"kind":kind,@"source":source,
  @"name":source.lastPathComponent,@"gain":@0.6,@"pan":@0,@"mute":@NO,@"solo":@NO} mutableCopy];
 [_tracks addObject:t];self.selected=key;return t;
}
-(NSDictionary *)document {
 return @{@"version":@1,@"tracks":[[NSArray alloc]initWithArray:_tracks copyItems:YES],@"selected":_selected};
}
+(instancetype)read:(NSDictionary *)doc {
 if(![doc isKindOfClass:NSDictionary.class]||![@1 isEqual:doc[@"version"]]||
    ![doc[@"tracks"] isKindOfClass:NSArray.class]||[doc[@"tracks"] count]>32)return nil;
 RelayProject *p=[self new];NSMutableSet *keys=[NSMutableSet set];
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
  [keys addObject:t[@"id"]];[p.tracks addObject:[t mutableCopy]];
 }
 if(![keys containsObject:doc[@"selected"]]&&!(keys.count==0&&[@"" isEqual:doc[@"selected"]]))return nil;
 p.selected=doc[@"selected"];return p;
}
@end
