#pragma once
#include "BeatClock.h"
#include "LiveTransport.h"
#include <array>
#include <atomic>
#include <cstddef>

struct ProjectNote {uint32_t tick,duration;uint8_t key,velocity;};
static_assert(sizeof(ProjectNote)==12);
struct RustPublisher;
struct RustPlayer;
struct ClipEndpoints {RustPublisher *publisher;RustPlayer *player;};
using ClipSend=void(*)(void *,uint8_t,uint8_t,uint32_t);
extern "C" {
 ClipEndpoints relay_clip_create();
 void relay_clip_destroy(ClipEndpoints);
 bool relay_clip_compile(RustPublisher *,uint8_t,bool,bool,const ProjectNote *,size_t);
 bool relay_clip_begin(RustPlayer *,Transport::Block,double,bool,void *,ClipSend);
 unsigned relay_clip_until(RustPlayer *,unsigned,void *,ClipSend);
}

// Control-thread input only. Rust compiles and publishes the ordered edges.
struct Clip {
    static constexpr unsigned limit=256;
    std::array<ProjectNote,limit> notes;
    unsigned size=0,length=BeatClock::bar;
    bool loop=true,enabled=true;
    bool add(unsigned tick,unsigned duration,unsigned key,unsigned velocity){
        if(size>=limit||tick>=length||!duration||duration>length-tick||
           key>127||!velocity||velocity>127)return false;
        notes[size++]={tick,duration,uint8_t(key),uint8_t(velocity)};
        return true;
    }
    bool compile(RustPublisher *publisher=nullptr) const {
        if(!length||length%BeatClock::bar||length>16*BeatClock::bar)return false;
        return relay_clip_compile(publisher,length/BeatClock::bar,loop,enabled,notes.data(),size);
    }
};

class ClipPlayer {
    const ClipEndpoints endpoints=relay_clip_create();
    bool active=false;
    template<class Send>
    static void emit(void *context,uint8_t key,uint8_t velocity,uint32_t offset) noexcept {
        (*static_cast<Send *>(context))(key,velocity,offset);
    }
public:
    ClipPlayer()=default;
    ClipPlayer(const ClipPlayer &)=delete;
    ~ClipPlayer(){relay_clip_destroy(endpoints);}
    std::atomic<unsigned> triggers{0};
    bool publish(const Clip &clip){return clip.compile(endpoints.publisher);}
    template<class Send>
    void begin(Transport::Block block,double rate,bool panic,Send send){
        active=relay_clip_begin(endpoints.player,block,rate,panic,&send,emit<Send>);
    }
    template<class Send>
    void until(unsigned exclusive,Send send){
        if(!active)return;
        auto count=relay_clip_until(endpoints.player,exclusive,&send,emit<Send>);
        if(count)triggers.fetch_add(count,std::memory_order_relaxed);
    }
};
