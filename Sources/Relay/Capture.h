#pragma once
#include <atomic>
#include <cstdint>
#include <memory>

// The producer cannot wait for disk I/O or a preempted reader. Pack each
// stereo pair into a single lock-free value, and reject overwritten reads.
class CaptureRing {
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    static_assert(sizeof(float)*2 == sizeof(uint64_t));
    std::unique_ptr<std::atomic<uint64_t>[]> data;
    size_t capacity = 0;
    std::atomic<uint64_t> reserved{0};
public:
    std::atomic<uint64_t> frames{0};
    void configure(size_t samples) {
        data.reset(new std::atomic<uint64_t>[samples]);
        capacity = samples;
        for(size_t i=0;i<capacity;i++) data[i].store(0,std::memory_order_relaxed);
        reset();
    }
    void reset() {
        reserved = 0;
        frames = 0;
    }
    void append(const float *l,const float *r,unsigned count) {
        const auto start = frames.load(std::memory_order_relaxed);
        reserved = start + count;
        for(unsigned i=0;i<count;i++) {
            float pair[2]={l[i],r[i]};
            uint64_t bits;
            __builtin_memcpy(&bits,pair,sizeof(bits));
            data[(start+i)%capacity].store(bits,std::memory_order_release);
        }
        frames = start + count;
    }
    bool read(uint64_t end,size_t count,float *dest) const {
        if(count>capacity || count>end || end>frames.load()) return false;
        const auto start=end-count;
        for(size_t i=0;i<count;i++){
            auto pair=data[(start+i)%capacity].load(std::memory_order_acquire);
            __builtin_memcpy(dest+2*i,&pair,sizeof(pair));
        }
        return reserved.load()-start<=capacity;
    }
};
