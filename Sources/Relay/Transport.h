#pragma once
#include "BeatClock.h"
#include <atomic>
#include <algorithm>
#include <cstdint>

// One control thread, one audio thread. A generation preserves a stop/rewind
// even if Play is requested again before the next callback.
class Transport {
    // Bit 0 is play, bits 1..9 are BPM, bits 10..63 are the rewind generation.
    std::atomic<uint64_t> request{120u<<1};
    uint64_t generation=0, cursor=0;
    bool wasRunning=false;
    std::atomic<uint64_t> visible{0},runStart{0};
    // Publish the DAC presentation time together with its transport frame.
    // Only the UI may retry a read. The audio thread never waits on drawing.
    std::atomic<uint64_t> sequence{0},hostTime{0},firstFrame{0};
public:
    unsigned bpm() const {return unsigned(request.load()>>1)&511;}
    // Tempo edits start a new epoch. Publish the new speed with the rewind.
    bool setTempo(unsigned value) {
        if(value<30||value>300)return false;
        if(value!=bpm()){request.store(((request.load()>>10)+1)*1024+(value<<1));}
        return true;
    }
    struct Block { uint64_t start; bool running, rewind; unsigned bpm; };

    void play()  { request.fetch_or(1); }
    void pause() { request.fetch_and(~uint64_t(1)); }
    void stop()  { request.store((request.load() & ~uint64_t(1))+1024); }
    bool running() const { return request.load() & 1; }
    uint64_t position() const { return visible.load(); }

    double displayFrame(uint64_t target,double framesPerHostTick) const {
        for(int attempt=0;attempt<3;++attempt){
            auto stamp=sequence.load();
            if(stamp&1)continue;
            auto host=hostTime.load(),first=firstFrame.load(),end=visible.load(),floor=runStart.load();
            if(sequence.load()!=stamp)continue;
            if(!host||!target||first==end)return double(end);
            double delta=target>=host?double(target-host):-double(host-target);
            // Never advance beyond rendered audio if output stalls.
            return std::clamp(first+delta*framesPerHostTick,double(floor),double(end));
        }
        return double(position());
    }

    Block advance(unsigned frames,uint64_t presentation=0) {
        const auto command=request.load();
        const auto speed=unsigned(command>>1)&511;
        bool rewind=(command>>10)!=generation;
        if(rewind) {generation=command>>10; cursor=0;}
        Block block{cursor,bool(command&1),rewind,speed};
        // Keep presenting the final queued block until the DAC reaches its end.
        // On resume a future timestamp must never move the display backwards.
        bool resume=block.running&&!wasRunning;
        wasRunning=block.running;
        if(!block.running&&!rewind)return block;
        if(block.running) cursor+=frames;
        ++sequence;
        if(resume||rewind)runStart=block.start;
        firstFrame=block.start;
        hostTime=presentation;
        visible.store(cursor);
        ++sequence;
        return block;
    }
};
