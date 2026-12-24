#pragma once
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>

struct MidiBlock {
    uint64_t start;
    double framesPerTick;
    unsigned frames;

    double position(uint64_t time) const {
        return time <= start ? 0 : std::round((time - start) * framesPerTick);
    }
};

// Map incoming host ticks to the interval preceding the render request.
// Keep a fixed lead relative to presentation time so callback jitter doesn't
// move the event grid. Re-anchor on device restart or a clock discontinuity.
struct MidiClock {
    double framesPerTick = 1;
    uint64_t lead = 0, previous = 0;
    unsigned previousFrames = 0;

    MidiBlock block(uint64_t presentation, uint64_t now, unsigned n) {
        if (!presentation) presentation = now;
        if (!previous || presentation <= previous ||
            std::abs((presentation - previous) * framesPerTick - previousFrames) > 2) {
            auto lookback = uint64_t(std::round(n / framesPerTick));
            lead = presentation - std::min(presentation, now > lookback ? now - lookback : 0);
        }
        previous = presentation;
        previousFrames = n;
        return {presentation - lead, framesPerTick, n};
    }
};

struct MidiEvent {
    uint64_t time;
    uint32_t word;
    uint32_t source;
    uint64_t sequence, target;
    bool operator<(const MidiEvent &other) const {
        return time == other.time ? sequence > other.sequence : time > other.time;
    }
};

// Producers never wait. The consumer alone owns the pending min-heap.
// Limit the total backlog (including future events) to the same fixed budget.
class Scheduler {
public:
    static constexpr unsigned capacity = 2048;
    std::atomic<unsigned> drops{0};
    std::atomic<bool> panic{false};

    void push(uint32_t word, uint64_t time = 0, uint32_t source = 0, uint64_t target = 0) {
        if (writing.test_and_set()) {
            overflow();
            return;
        }
        auto h = head.load();
        if (h - consumed.load() >= capacity) overflow();
        else {
            incoming[h % capacity] = {time, word, source, h, target};
            head = h + 1;
        }
        writing.clear();
    }

    template<class F>
    void dispatch(MidiBlock block, F deliver) {
        const auto end = head.load();
        while (read < end) {
            pending[size++] = incoming[read++ % capacity];
            std::push_heap(pending, pending + size);
        }
        while (size) {
            double frame = block.position(pending[0].time);
            if (frame >= block.frames) break;
            std::pop_heap(pending, pending + size);
            deliver(pending[--size], unsigned(frame));
            ++consumed;
        }
    }

    void discard() {
        read = head.load();
        size = 0;
        consumed = read;
    }

private:
    MidiEvent incoming[capacity], pending[capacity];
    std::atomic<uint64_t> head{0}, consumed{0};
    std::atomic_flag writing = ATOMIC_FLAG_INIT;
    uint64_t read = 0;
    unsigned size = 0;

    void overflow() {
        ++drops;
        panic = true;
    }
};
