#pragma once
#include "BeatClock.h"
#include <atomic>
#include <algorithm>
#include <cstdint>

struct RustController;
struct RustCursor;
struct TransportEndpoints { RustController *control; RustCursor *render; };
enum class TransportMode : uint64_t { Stopped, Playing, Paused };
struct TransportBlock { uint64_t start; bool running, rewind; uint16_t bpm; };
struct TransportPlan {
    TransportBlock block;
    uint64_t start,end;
    bool wrapped;

    // Slice only timeline reads. Live input, AUs and meters see one device buffer.
    template<class Read> void read(unsigned frames,Read readSpan)const{
        unsigned offset=0;
        uint64_t frame=block.start;
        while(offset<frames){
            unsigned count=end?unsigned(std::min<uint64_t>(frames-offset,end-frame)):frames-offset;
            readSpan(frame,offset,count);
            offset+=count;
            frame=start;
        }
    }
};
static_assert(sizeof(TransportBlock)==16&&sizeof(TransportPlan)==40);

extern "C" {
 TransportEndpoints relay_transport_create();
 void relay_transport_destroy(TransportEndpoints);
 TransportMode relay_transport_mode(const RustController *);
 uint16_t relay_transport_bpm(const RustController *);
 bool relay_transport_set_tempo(RustController *,unsigned);
 void relay_transport_play(RustController *);
 bool relay_transport_play_from(RustController *,uint64_t);
 bool relay_transport_valid_loop(uint64_t,uint64_t);
 bool relay_transport_set_loop(RustController *,uint64_t,uint64_t);
 bool relay_transport_play_loop(RustController *,uint64_t,uint64_t);
 void relay_transport_clear_loop(RustController *);
 void relay_transport_pause(RustController *);
 bool relay_transport_seek(RustController *,uint64_t);
 void relay_transport_stop(RustController *);
 uint64_t relay_transport_position(const RustController *);
 double relay_transport_display(const RustController *,uint64_t,double);
 TransportPlan relay_transport_plan_when(RustCursor *,unsigned,uint64_t,void *,bool (*)(void *,const TransportPlan *));
 TransportPlan relay_transport_advance(RustCursor *,unsigned,uint64_t);
}

class Transport {
    const TransportEndpoints endpoints=relay_transport_create();
public:
    using Mode=TransportMode;
    using Block=TransportBlock;
    using Plan=TransportPlan;
    Transport()=default;
    Transport(const Transport &)=delete;
    ~Transport(){relay_transport_destroy(endpoints);}
    static bool validTempo(unsigned value){return value>=30&&value<=300;}
    unsigned bpm() const {return relay_transport_bpm(endpoints.control);}
    bool setTempo(unsigned value){return relay_transport_set_tempo(endpoints.control,value);}
    Mode mode() const {return relay_transport_mode(endpoints.control);}
    bool running() const {return mode()==Mode::Playing;}
    void play(){relay_transport_play(endpoints.control);}
    bool playFrom(uint64_t frame){return relay_transport_play_from(endpoints.control,frame);}
    static bool validLoop(uint64_t start,uint64_t end){return relay_transport_valid_loop(start,end);}
    bool setLoop(uint64_t start,uint64_t end){return relay_transport_set_loop(endpoints.control,start,end);}
    bool playLoop(uint64_t start,uint64_t end){return relay_transport_play_loop(endpoints.control,start,end);}
    void clearLoop(){relay_transport_clear_loop(endpoints.control);}
    void pause(){relay_transport_pause(endpoints.control);}
    bool seek(uint64_t frame){return relay_transport_seek(endpoints.control,frame);}
    void stop(){relay_transport_stop(endpoints.control);}
    uint64_t position() const {return relay_transport_position(endpoints.control);}
    double displayFrame(uint64_t target,double scale) const {
        return relay_transport_display(endpoints.control,target,scale);
    }
    Block advance(unsigned frames,uint64_t presentation=0){return plan(frames,presentation).block;}
    template<class Ready> Plan planWhen(unsigned frames,uint64_t presentation,Ready ready){
        return relay_transport_plan_when(endpoints.render,frames,presentation,&ready,[](void *ctx,const Plan *p){
            return (*static_cast<Ready *>(ctx))(*p);
        });
    }
    Plan plan(unsigned frames,uint64_t presentation=0){
        return relay_transport_advance(endpoints.render,frames,presentation);
    }
};
