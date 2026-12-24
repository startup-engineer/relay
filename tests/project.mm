#import "../Sources/Relay/Project.h"
#include <cassert>
int main(){@autoreleasepool{
 RelayProject *p=[RelayProject new];
 assert([RelayProject read:p.document]);
 auto a=[p add:@"Serum2" kind:@"instrument"];
 auto b=[p add:@"/tmp/example.wav" kind:@"sample"];
 assert([p update:0 values:@{@"mute":@YES}]);
 assert([p update:1 values:@{@"pan":@-0.5}]);
 auto doc=p.document;
 assert([p update:1 values:@{@"pan":@1}]);
 auto q=[RelayProject read:doc];
 assert(q.tracks.count==2&&[q.selected isEqual:b[@"id"]]);
 assert([q.tracks[0][@"mute"] boolValue]&&[q.tracks[1][@"pan"] floatValue]==-0.5);
 assert(![q update:0 values:@{@"id":b[@"id"]}]);
 assert(![p update:0 values:@{@"gain":@2}]);
 assert(![q append:a]);
 assert([q.document isEqual:doc]);
 NSMutableDictionary *bad=[doc mutableCopy];
 bad[@"tracks"]=@[a,a];assert(![RelayProject read:bad]);
 [q move:1 to:0];assert(q.selectedIndex==0);
 [q remove:0];assert([q.selected isEqual:a[@"id"]]);
 [q remove:0];assert(q.selectedIndex==NSNotFound);
 assert([q.selected isEqual:@""]);
 assert([doc[@"tracks"] count]==2);
 MixChannel x,y;float v=1,l=0,r=0;x.gain=.5;y.gain=.25;y.pan=1;
 x.sum(&v,&v,&l,&r,1,false);y.sum(&v,&v,&l,&r,1,false);
 assert(l==.5&&r==.75);
 assert(x.meters[0].drain()==.5&&x.meters[1].drain()==.5);
 assert(y.meters[0].drain()==0&&y.meters[1].drain()==.25);
 MeterPeak capture;
 capture.publish(.75f);capture.publish(.01f);
 assert(capture.drain()==.75f&&capture.drain()==0);
 x.mute=true;x.sum(&v,&v,&l,&r,1,false);assert(l==.5);
 y.sum(&v,&v,&l,&r,1,true);assert(r==.75);
 assert(x.meters[0].drain()==0&&y.meters[1].drain()==0);
 y.solo=true;y.sum(&v,&v,&l,&r,1,true);assert(r==1);
 puts("PASS: track identities, project round trip, invalid data, stereo mix, pan, mute, solo");
}}
