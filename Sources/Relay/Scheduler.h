#pragma once
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#ifdef RELAY_RUST
#include <cstddef>
struct MidiClock;
extern "C" uint64_t relay_midi_start(MidiClock *,uint64_t,uint64_t,uint32_t);
#endif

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
#ifdef RELAY_RUST
        const auto start=relay_midi_start(this,presentation,now,n);
        return {start,framesPerTick,n};
#else
        if (!presentation) presentation = now;
        if (!previous || presentation <= previous ||
            std::abs((presentation - previous) * framesPerTick - previousFrames) > 2) {
            auto lookback = uint64_t(std::round(n / framesPerTick));
            lead = presentation - std::min(presentation, now > lookback ? now - lookback : 0);
        }
        previous = presentation;
        previousFrames = n;
        return {presentation - lead, framesPerTick, n};
#endif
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

#ifdef RELAY_RUST
// ABI shared with rust/live-midi. The consumer owns the producer storage.
// Only the producer pointer may be used concurrently with dispatch.
struct RelayMidiProducer;
struct RelayMidiConsumer;
struct RelayMidiHandles { const RelayMidiProducer *producer; RelayMidiConsumer *consumer; };
struct RelayMidiDelivery { MidiEvent event; uint32_t frame; };
struct RelayMidiBatch { const RelayMidiDelivery *events; size_t count; };
static_assert(sizeof(MidiClock)==32 && offsetof(MidiClock,previousFrames)==24);
static_assert(sizeof(MidiEvent)==32 && offsetof(MidiEvent,sequence)==16);
static_assert(sizeof(RelayMidiDelivery)==40 && offsetof(RelayMidiDelivery,frame)==32);
extern "C" {
    RelayMidiHandles relay_midi_create();
    void relay_midi_destroy(RelayMidiConsumer *);
    bool relay_midi_push(const RelayMidiProducer *,uint32_t,uint64_t,uint32_t,uint64_t);
    RelayMidiBatch relay_midi_dispatch(RelayMidiConsumer *,uint64_t,double,uint32_t);
    void relay_midi_discard(RelayMidiConsumer *);
}
#endif

// Producers never wait. The consumer alone owns the pending min-heap.
// Limit the total backlog (including future events) to the same fixed budget.
class Scheduler {
public:
    static constexpr unsigned capacity = 2048;
    std::atomic<unsigned> drops{0};
    std::atomic<bool> panic{false};

    template<class F>
    void dispatch(MidiBlock block, F deliver) {
        dispatch(block, []{}, deliver);
    }

#ifdef RELAY_RUST
    Scheduler() = default;
    Scheduler(const Scheduler &) = delete;
    Scheduler &operator=(const Scheduler &) = delete;
    ~Scheduler() { relay_midi_destroy(handles.consumer); }

    void push(uint32_t word, uint64_t time = 0, uint32_t source = 0, uint64_t target = 0) {
        if (!relay_midi_push(handles.producer,word,time,source,target)) overflow();
    }

    template<class Begin, class F>
    void dispatch(MidiBlock block, Begin begin, F deliver) {
        // Rust retains this batch until the next consumer call. Never expose
        // the borrowed memory to the router or invoke a callback from Rust.
        const auto batch=relay_midi_dispatch(handles.consumer,block.start,block.framesPerTick,block.frames);
        begin();
        for (size_t i=0; i<batch.count; ++i)
            deliver(batch.events[i].event,batch.events[i].frame);
    }

    void discard() { relay_midi_discard(handles.consumer); }

private:
    const RelayMidiHandles handles=relay_midi_create();
#else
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

    template<class Begin, class F>
    void dispatch(MidiBlock block, Begin begin, F deliver) {
        const auto end = head.load();
        begin();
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
#endif

    void overflow() {
        ++drops;
        panic = true;
    }
};
