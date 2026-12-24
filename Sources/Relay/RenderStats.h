#pragma once
#include <atomic>
#include <cstdint>

// Single audio writer. Publish a rolling cost estimate at roughly 4 Hz.
// A budget overrun measures callback work, not device underruns or scheduler latency.
class RenderStats {
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    uint64_t work=0, budget=0;
    unsigned high=0;
public:
    std::atomic<unsigned> loadPermille{0}, peakPermille{0}, blockSize{0};
    std::atomic<uint64_t> overruns{0}, failures{0};

    void record(uint64_t elapsedNs,unsigned frames,double rate,bool failed) {
        if(failed)++failures;
        if(!frames)return;
        auto duration=uint64_t(frames*1e9/rate);
        if(elapsedNs>duration)++overruns;
        work+=elapsedNs;
        budget+=duration;
        auto cost=unsigned(elapsedNs*1000/duration);
        if(cost>high)peakPermille=high=cost;
        if(budget>=250000000){
            loadPermille=unsigned(work*1000/budget);
            blockSize=frames;
            work=budget=0;
        }
    }
};
