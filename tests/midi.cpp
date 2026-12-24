#include "../Sources/Relay/MidiSources.h"
#include <cassert>
#include <vector>
#include <cstdio>

static void hotplug(){
 MidiRouter router;
 MidiSources sources;
 MidiEndpoint a(1),b(2);
 router.selected=a.id;
 unsigned tokens[4]{},connections=0,removals=0;
 auto scan=[&](std::vector<uint32_t> online,uint32_t removed=0){
  return sources.reconcile(router,online,removed,[&](unsigned id,unsigned token){
   if(id==3)return false;
   tokens[id]=token;++connections;return true;
  },[&](unsigned){++removals;});
 };
 std::vector<unsigned> sent;
 auto block=[&](unsigned start){
  router.render({start,1,64},2,[&](unsigned i)->MidiEndpoint&{return i?b:a;},
   [&](unsigned i,unsigned s,unsigned k,unsigned v,unsigned frame){
    assert(frame==0);
    sent.push_back((i<<24)|(s<<16)|(k<<8)|v);
    return 0;
   });
 };
 assert(scan({1,2,3})==2);
 auto old=tokens[1],other=tokens[2];
 assert(scan({2,1})==2&&tokens[1]==old&&tokens[2]==other&&connections==2);
 // Same key and sustain on the same endpoint. A alone owns sostenuto.
 for(auto src:{old,other}){
  router.receive(0x20904050,0,src);
  router.receive(0x20b0407f,0,src);
 }
 router.receive(0x20b0427f,0,old);
 router.receive(0x20904250,256,old);
 block(0);
 assert(a.on==2&&router.held==2);
 // Disconnect and reconnect before rendering, even reusing the endpoint ID.
 assert(scan({2,1},1)==2&&tokens[1]!=old&&tokens[2]==other&&removals==1);
 router.selected=b.id;
 router.receive(0x20904350,0,old); // In-flight callback from retired connection.
 router.receive(0x20904050,0,tokens[1]);
 sent.clear();block(64);
 assert((sent==std::vector<unsigned>{0x804000,0xb04200,0x1904050}));
 assert(router.held==2&&a.off==1&&b.on==1);
 assert(scan({1})==1);
 sent.clear();block(128);
 assert((sent==std::vector<unsigned>{0x804000,0xb04000}));
 assert(router.held==1&&a.off==2);
 router.receive(0x20904000,0,tokens[1]);
 sent.clear();block(256);
 assert((sent==std::vector<unsigned>{0x1804000}));
 assert(!router.held&&!router.unmatched&&!router.drops&&!router.resets);
 assert(scan({})==0&&removals==3);
 puts("PASS: MIDI reordering, removal, shared sustain, reconnect and stale queued events");
}

int main(){
 hotplug();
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
