#pragma once
#include "Transport.h"
#include <algorithm>
#include <array>
#include <bitset>

#ifdef RELAY_RUST
#include "LiveClip.h"
#else
// Immutable after publication. Compile on the control thread only.
struct Clip {
    static constexpr unsigned limit=256;
    struct Edge { unsigned tick,key,velocity; };
    std::array<Edge,2*limit> edges{};
    unsigned size=0,length=BeatClock::bar;
    bool loop=true,enabled=true;
    bool add(unsigned tick,unsigned duration,unsigned key,unsigned velocity) {
        if(size>=edges.size()||tick>=length||!duration||duration>length-tick||
           key>127||!velocity||velocity>127)return false;
        edges[size++]={tick,key,velocity};
        edges[size++]={tick+duration,key,0};
        return true;
    }
    bool compile() {
        if(!length||length%BeatClock::bar||length>16*BeatClock::bar)return false;
        std::sort(edges.begin(),edges.begin()+size,[](Edge a,Edge b){
            if(a.tick!=b.tick)return a.tick<b.tick;
            if(bool(a.velocity)!=bool(b.velocity))return !a.velocity;
            return a.key<b.key;
        });
        std::bitset<128> held;
        for(unsigned i=0;i<size;++i){
            auto e=edges[i];
            if(held[e.key]==bool(e.velocity))return false;
            held[e.key]=bool(e.velocity);
        }
        return held.none();
    }
};

// Single control writer and audio reader exchange a complete clip at block start.
// A per-track cursor merges scheduled edges with timestamped keyboard events.
class ClipPlayer {
    Clip slots[3];
    static constexpr unsigned dirty=4;
    unsigned writer=1,reader=0;
    std::atomic<unsigned> middle{2};
    std::bitset<128> held;
    uint64_t base=0,start=0;
    unsigned next=0;
    BeatClock clock{};
    bool active=false;
public:
    std::atomic<unsigned> triggers{0};
    void publish(const Clip &clip) {
        slots[writer]=clip;
        writer=middle.exchange(writer|dirty)&~dirty;
    }
    template<class Send>
    void begin(Transport::Block block,double rate,bool panic,Send send) {
        bool changed=middle.load()&dirty;
        if(changed)reader=middle.exchange(reader)&~dirty;
        const auto &clip=slots[reader];
        active=block.running&&!panic&&clip.enabled&&clip.size;
        if((changed||block.rewind||!active)&&held.any()){
            for(unsigned k=0;k<128;++k)if(held[k])send(k,0,0);
            held.reset();
        }
        if(!active)return;
        clock={rate,double(block.bpm)};
        start=block.start;
        auto first=clock.lower(start);
        // Include the previous iteration's final releases at a shared boundary.
        base=clip.loop&&first ? (first-1)/clip.length*clip.length : 0;
        auto it=clip.edges.begin();
        next=unsigned(std::lower_bound(it,it+clip.size,first-base,
            [](Clip::Edge e,uint64_t t){return e.tick<t;})-it);
    }
    template<class Send>
    void until(unsigned exclusive,Send send) {
        const auto &clip=slots[reader];
        while(active){
            if(next==clip.size){
                if(!clip.loop){active=false;break;}
                base+=clip.length;next=0;
            }
            auto e=clip.edges[next];
            auto offset=clock.frame(base+e.tick)-start;
            if(offset>=exclusive)break;
            ++next;
            if(!e.velocity&&!held[e.key])continue;
            held[e.key]=bool(e.velocity);
            if(e.velocity)++triggers;
            send(e.key,e.velocity,unsigned(offset));
        }
    }
};
#endif
