#include "../Sources/Relay/Sampler.h"
#include <cassert>
#include <cstdio>
#include <random>
#include <cstring>

// A one-frame reference catches changes to hit ordering, voice stealing,
// gate lengths and choke tails when the same input is delivered in larger blocks.
static void checkBlockEquivalence(bool dump){
    constexpr unsigned size=1024;
    float pcm[256],a[size]{},b[size]{},c[size]{},d[size]{};
    for(unsigned i=0;i<256;++i)pcm[i]=float(int(i%13)-6)/7;
    Sampler single,batched;
    SliceMap map;
    assert(map.divide(4));
    single.publish(map);batched.publish(map);
    std::mt19937 random(761);
    for(unsigned start=0;start<size;){
        unsigned n=std::min(size-start,1+unsigned(random()%113));
        single.choke=batched.choke=bool(random()%2);
        for(unsigned i=0;i<n;++i){
            unsigned events=random()%4;
            for(unsigned j=0;j<events;++j){
                unsigned key=48+random()%4,velocity=random()%128;
                bool gated=random()%2;
                if(gated){
                    if(random()%2)velocity=0;
                    single.sequence(key,velocity,0);
                    batched.sequence(key,velocity,i);
                }else{
                    single.midi(144,key,velocity,0);
                    batched.midi(144,key,velocity,i);
                }
            }
            single.render(pcm,128,a+start+i,b+start+i,1,5);
        }
        batched.render(pcm,128,c+start,d+start,n,5);
        assert(single.activeMask==batched.activeMask.load());
        assert(single.triggerCount==batched.triggerCount.load());
        start+=n;
    }
    for(unsigned i=0;i<size;i++)assert(fabs(a[i]-c[i])<1e-5&&fabs(b[i]-d[i])<1e-5);
    if(dump){
        assert(fwrite(c,sizeof(float),size,stdout)==size);
        assert(fwrite(d,sizeof(float),size,stdout)==size);
        return;
    }
    puts("PASS: deterministic stereo output across irregular callback partitions");
}

int main(int argc,char **argv){
    const bool dump=argc==2&&!strcmp(argv[1],"--fixture");
    checkBlockEquivalence(dump);
    if(dump)return 0;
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
    assert(s.idle());
    s.preview(3);assert(!s.idle());s.render(data,32,left,right,1,2);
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
    Sampler tail;
    tail.sequence(48,127,0);tail.sequence(48,0,2);
    tail.render(src,64,l,r,3,4);
    assert(tail.activeMask==0&&!tail.idle());
    tail.render(src,64,l,r,3,4);
    assert(tail.idle());
    puts("PASS: per-sampler choke, cross-block fade, invalid keys, same-frame hits, preview and poly mode");
}
