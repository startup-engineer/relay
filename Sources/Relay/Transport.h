#pragma once
#include "BeatClock.h"
#include <atomic>
#include <cstdint>

// One control thread, one audio thread. A generation preserves a stop/rewind
// even if Play is requested again before the next callback.
class Transport {
    // Bit 0 is play, bits 1..9 are BPM, bits 10..63 are the rewind generation.
    std::atomic<uint64_t> request{120u<<1};
    uint64_t generation=0, cursor=0;
    std::atomic<uint64_t> visible{0};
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

    Block advance(unsigned frames) {
        const auto command=request.load();
        const auto speed=unsigned(command>>1)&511;
        bool rewind=(command>>10)!=generation;
        if(rewind) {generation=command>>10; cursor=0;}
        Block block{cursor,bool(command&1),rewind,speed};
        if(block.running) cursor+=frames;
        visible.store(cursor);
        return block;
    }
};
