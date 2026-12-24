#include "../Sources/Relay/Midi.h"
#include <cassert>
#include <vector>
#include <cstdio>
int main(){
 MidiClock clock;
 clock.framesPerTick=.5;
 auto first=clock.block(3000,2500,100);
 assert(first.start==2300);
 auto next=clock.block(3200,2700,100);
 assert(next.start==2500);
 Scheduler queue;
 queue.push(1,2500);queue.push(2,2310);queue.push(3,2000);
 queue.push(4,2310);queue.push(5,2498);
 std::vector<unsigned> observed;
 auto deliver=[&](MidiEvent e,unsigned frame){observed.push_back(100*e.word+frame);};
 queue.dispatch(first,deliver);
 assert((observed==std::vector<unsigned>{300,205,405,599}));
 queue.dispatch(next,deliver);
 assert(observed.size()==5&&observed.back()==100);
 puts("PASS: host clock, stable ordering, late, future and boundary offsets");
 MidiRouter router;
 MidiEndpoint a(10),b(20);
 auto port=[&](unsigned i)->MidiEndpoint&{return i?b:a;};
 std::vector<unsigned> sent;
 auto render=[&]{
  router.render({0,1,64},2,port,[&](unsigned i,unsigned s,unsigned k,unsigned v,unsigned offset){
   sent.push_back((i<<24)|(s<<16)|(k<<8)|v);return 0;
  });
 };
 auto event=[&](unsigned w,unsigned source=0){router.receive(w,0,source);};
 router.selected=10;
 event(0x20914050);event(0x20914050);
 router.selected=20;
 event(0x20914050,1);render();
 assert(sent.size()==3&&router.held==3&&a.on==2&&b.on==1);
 event(0x20914000,1);event(0x20814000);render();
 assert(sent[3]==0x1814000&&sent[4]==0x814000&&router.held==1);
 event(0x20b1407f);event(0x20814000);render();
 assert(sent[5]==0xb1407f&&sent[6]==0x1b1407f&&a.off==2);
 router.selected=0;event(0x20b14000);render();
 assert(sent[sent.size()-2]==0xb14000&&sent.back()==0x1b14000);
 event(0x20814000);render();assert(router.unmatched==1);
 router.selected=10;
 for(int i=0;i<10000;i++){
  event(0x20914050);event(0x20914000);
  if(i%64==63)render();
 }
 render();assert(a.on==a.off&&router.held==0&&router.drops==0);
 event(0x20914050);render();router.panic=true;render();
 assert(!router.held&&router.resets==1&&sent.back()==0x1b17800);
 for(unsigned i=0;i<=Scheduler::capacity;i++)event(0x20914050);
 assert(router.drops==1);render();assert(!router.held&&router.resets==2);
 puts("PASS: overlap, source ownership, track switch, sustain, rapid repeats, panic and overflow");
 // A queued event keeps its destination, even across a focus change before render.
 MidiRouter scheduled;
 MidiEndpoint original(1),replacement(2);
 MidiEndpoint *active=&original;
 auto single=[&](unsigned)->MidiEndpoint&{return *active;};
 std::vector<unsigned> offsets;
 auto sink=[&](unsigned,unsigned,unsigned,unsigned,unsigned frame){
  offsets.push_back(frame);return 0;
 };
 scheduled.selected=1;
 scheduled.receive(0x20904040,107,0);
 scheduled.selected=0;
 scheduled.receive(0x20804000,164,0);
 scheduled.render({100,1,64},1,single,sink);
 assert(original.on==1&&scheduled.held==1&&offsets[0]==7);
 scheduled.render({164,1,64},1,single,sink);
 assert(original.off==1&&scheduled.held==0&&offsets[1]==0);

 // Reusing the same graph slot cannot retarget a previous track's release.
 scheduled.selected=1;
 scheduled.receive(0x20904040,0,0);
 scheduled.render({228,1,64},1,single,sink);
 active=&replacement;
 scheduled.selected=2;
 scheduled.receive(0x20804000,0,0);
 scheduled.render({292,1,64},1,single,sink);
 assert(scheduled.held==0&&replacement.off==0&&offsets.size()==3);

 // An AU error requests recovery on the next buffer without retrying inline.
 scheduled.receive(0x20904040,0,0);
 scheduled.render({356,1,64},1,single,[](unsigned,unsigned,unsigned,unsigned,unsigned){return -1;});
 assert(replacement.failures==1&&scheduled.panic);
 scheduled.render({420,1,64},1,single,sink);
 assert(scheduled.resets==1&&!scheduled.panic&&scheduled.held==0);
 puts("PASS: routed offsets, retired track isolation and AU error recovery");
}
