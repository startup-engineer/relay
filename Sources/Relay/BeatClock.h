#pragma once
#include <cmath>
#include <cstdint>

// 4/4. Round absolute positions once, never accumulate rounded beat lengths.
struct BeatClock {
    static constexpr unsigned ppq=960, bar=4*ppq;
    double rate, bpm;
    double framesPerTick() const { return rate*60/(bpm*ppq); }
    uint64_t frame(uint64_t tick) const { return std::llround(tick*framesPerTick()); }
    double tick(uint64_t frame) const { return frame/framesPerTick(); }
    static uint64_t snap(uint64_t tick,unsigned grid) {
        return grid ? (tick+grid/2)/grid*grid : tick;
    }
    struct Position { uint64_t bar; unsigned beat, tick; };
    Position position(uint64_t sample) const {
        auto t=uint64_t(std::floor(tick(sample)));
        if(frame(t+1)<=sample) ++t;
        return {1+t/bar,1+unsigned(t%bar)/ppq,unsigned(t%ppq)};
    }
    // First tick whose event belongs to this or a later callback.
    uint64_t lower(uint64_t sample) const {
        auto t=uint64_t(std::floor(tick(sample)));
        return t+(frame(t)<sample);
    }
};
