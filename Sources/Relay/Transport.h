#pragma once
#include <atomic>
#include <cstdint>

// One control thread, one audio thread. A generation preserves a stop/rewind
// even if Play is requested again before the next callback.
class Transport {
    std::atomic<uint64_t> request{0};
    uint64_t generation=0, cursor=0;
    std::atomic<uint64_t> visible{0};
public:
    struct Block { uint64_t start; bool running, rewind; };

    void play()  { request.fetch_or(1); }
    void pause() { request.fetch_and(~uint64_t(1)); }
    void stop()  { request.store((request.load() & ~uint64_t(1))+2); }
    bool running() const { return request.load() & 1; }
    uint64_t position() const { return visible.load(); }

    Block advance(unsigned frames) {
        const auto command=request.load();
        bool rewind=(command>>1)!=generation;
        if(rewind) {generation=command>>1; cursor=0;}
        Block block{cursor,bool(command&1),rewind};
        if(block.running) cursor+=frames;
        visible.store(cursor);
        return block;
    }
};
