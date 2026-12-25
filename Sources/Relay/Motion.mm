// AppKit main thread only. One interpolation per visual target. Blocks hold
// view values, never a Track or a graph. No timers or audio-thread work.
struct Timing {
 double length=0;
 bool musical=false,linear=false;
};
struct ViewMotion {
 NSView *target;
 NSString *operation,*client;
 Timing timing;
 double start;
 void (^apply)(double);
 void (^cancel)();
};
static std::vector<ViewMotion> motions;
static NSMutableArray<NSDictionary*> *motionHistory;

static NSDictionary *motionStatus(const ViewMotion &motion,NSString *status){
 NSMutableDictionary *receipt=[@{@"operation":motion.operation,@"command":@"ui",@"status":status} mutableCopy];
 if(motion.client)receipt[@"client"]=motion.client;
 return [receipt copy];
}
static void finishMotion(size_t i,bool cancelled){
 auto &m=motions[i];
 if(cancelled&&m.cancel)m.cancel();
 if(!motionHistory)motionHistory=[NSMutableArray array];
 if(motionHistory.count>=64)[motionHistory removeObjectAtIndex:0];
 [motionHistory addObject:motionStatus(m,cancelled?@"cancelled":@"succeeded")];
 motions.erase(motions.begin()+i);
}
static void cancelMotion(NSView *target=nil){
 for(size_t i=motions.size();i-->0;)if(!target||motions[i].target==target)finishMotion(i,true);
}
static NSDictionary *motionReceipt(NSString *token){
 for(auto &m:motions)if([m.operation isEqual:token])
  return motionStatus(m,@"pending");
 for(NSDictionary *r in motionHistory)if([r[@"operation"] isEqual:token])return r;
 return nil;
}
static NSArray *activeMotions(){
 NSMutableArray *tokens=[NSMutableArray array];
 for(auto &m:motions)[tokens addObject:m.operation];
 return tokens;
}
static double interpolate(double a,double b,double t){return t>=1?b:a+(b-a)*t;}
static NSString *transition(NSView *target,Timing timing,void (^apply)(double),void (^cancel)()=nil,NSString *client=nil){
 cancelMotion(target);
 if(!timing.length){apply(1);return nil;}
 NSString *token=NSUUID.UUID.UUIDString;
 double start=timing.musical?displayedFrame():CACurrentMediaTime();
 motions.push_back({target,token,client,timing,start,apply,cancel});
 return token;
}
static void advanceMotions(double now,double frame){
 auto timer=uiStats.measure(DesktopStats::Motion);
 for(size_t i=motions.size();i-->0;){
  auto &m=motions[i];
  if(m.timing.musical&&(engine.transport.mode()==Transport::Mode::Stopped||frame<m.start)){
   finishMotion(i,true);continue;
  }
  double value=m.timing.musical?frame:now;
  double t=std::clamp((value-m.start)/m.timing.length,0.,1.);
  m.apply(m.timing.linear?t:t*t*(3-2*t));
  if(t>=1)finishMotion(i,false);
 }
}
