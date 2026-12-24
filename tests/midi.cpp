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
 MidiInbox box;
 std::vector<unsigned> sent;
 auto record=[&](unsigned s,unsigned k,unsigned v,unsigned){sent.push_back((s<<16)|(k<<8)|v);return 0;};
 box.push(0x20914050);box.push(0x20914000);box.drain({0,1,64},record);
 assert(sent.size()==2&&sent.back()==0x814000&&!box.held[1][64]);
 box.push(0x20914050);box.push(0x20914050);box.drain({0,1,64},record);
 assert(sent.size()==5&&sent[3]==0x814000);
 box.panic=true;box.drain({0,1,64},record);
 assert(!box.held[1][64]&&sent[5]==0xb14000&&sent.back()==0xb17800);
 for(unsigned i=0;i<=MidiInbox::capacity;i++)box.push(0x20914050);
 assert(box.drops==1);box.drain({0,1,64},record);
 puts("PASS: MIDI release, repeated key, pedal reset, panic and overflow");
}
