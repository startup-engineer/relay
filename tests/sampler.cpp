#include "../Sources/Relay/Sampler.h"
#include <cassert>
#include <cstdio>

int main(){
    SliceMap m;
    assert(m.divide(4)&&m.valid(32));
    assert(m.split(.125)&&m.slice(.125)==1&&m.edge[2]==.25);
    assert(!m.split(.125)&&!m.erase(0)&&m.erase(1)&&m.count==4);
    auto bad=m;
    bad.edge[1]=NAN;assert(!bad.valid(32));
    bad=m;bad.root=126;assert(!bad.valid(32));
    assert(!m.divide(33)&&!m.valid(3));
    Sampler s;
    float data[64]{},left[32]{},right[32]{};
    for(int i=0;i<32;i++){data[2*i]=i+1;data[2*i+1]=-i-1;}
    s.publish(m);
    s.midi(144,47,127,0);s.midi(144,52,127,0);
    s.midi(144,49,127,2);s.midi(128,49,0,3);
    s.midi(144,50,64,5);
    s.render(data,32,left,right,6,0);
    assert(left[0]==0&&left[1]==0&&left[2]==9&&right[4]==-11);
    assert(fabs(left[5]-(12+17*64.f/127))<.0001&&s.activeMask==6);
    s.render(data,32,left+6,right+6,26,0);
    assert(left[13]==0&&s.activeMask==0&&s.triggerCount==2);
    s.preview(3);s.render(data,32,left,right,1,2);
    assert(s.activeMask==8&&left[0]>0&&left[0]<25);
    s.stop();s.render(data,32,left,right,1,2);assert(!s.activeMask);
    assert(m.divide(32));s.publish(m);
    s.midi(144,79,127,0);s.render(data,32,left,right,1,0);
    assert(s.lastSlice==31&&!s.activeMask);
    puts("PASS: slice editing, velocity, one-shot boundaries, offsets, polyphony, preview and stop");
    Sampler mono;
    mono.choke=true;
    SliceMap halves;
    assert(halves.divide(2));
    mono.publish(halves);
    float src[128]{},l[128]{},r[128]{};
    for(unsigned i=0;i<32;i++){src[2*i]=1;src[2*(i+32)+1]=1;}
    mono.midi(144,48,127,0);mono.midi(144,49,127,6);
    mono.render(src,64,l,r,7,3);
    assert(l[5]==1&&r[5]==0&&l[6]==.75f&&r[6]==.25f);
    assert(mono.activeMask==2&&mono.activeVoices==1);
    mono.render(src,64,l+7,r+7,5,3);
    assert(l[7]==.5f&&l[8]==.25f&&l[9]==0&&r[9]==1);
    mono.midi(144,99,127,0);mono.render(src,64,l+12,r+12,1,3);
    assert(r[12]==1&&mono.activeMask==2);
    for(unsigned i=0;i<100;i++)mono.midi(144,48+i%2,127,0);
    mono.render(src,64,l+13,r+13,6,3);
    assert(mono.activeVoices==1&&mono.activeMask==2&&r[17]==1&&l[17]==0);
    mono.choke=false;
    mono.midi(144,48,127,0);mono.render(src,64,l+19,r+19,6,3);
    assert(mono.activeVoices==2&&mono.activeMask==3);
    mono.choke=true;
    mono.render(src,64,l+25,r+25,5,3);
    assert(mono.activeMask==1&&r[29]==0&&l[29]==1);
    mono.preview(1);mono.render(src,64,l+30,r+30,6,3);
    assert(mono.activeMask==2&&l[35]==0);
    puts("PASS: per-sampler choke, cross-block fade, invalid keys, same-frame hits, preview and poly mode");
}
