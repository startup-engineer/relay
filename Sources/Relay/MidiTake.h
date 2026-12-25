#pragma once
#include "Clip.h"

using MidiTakeNote=ProjectNote;
struct RustMidiTake;
struct MidiTakeView {
    const MidiTakeNote *notes;
    uint32_t count,start,merged,trimmed;
    bool overflow;
};
extern "C" {
    RustMidiTake *relay_take_create(double,uint32_t,uint64_t);
    void relay_take_destroy(RustMidiTake *);
    void relay_take_begin_frame(RustMidiTake *,uint64_t);
    void relay_take_push(RustMidiTake *,uint64_t,uint32_t,uint32_t);
    void relay_take_disconnect(RustMidiTake *,uint64_t,uint64_t);
    bool relay_take_finish(RustMidiTake *,uint64_t);
    MidiTakeView relay_take_view(const RustMidiTake *);
}

// One owner at a time. The control thread allocates before publication and
// calls finish only after retiring the take. No cross-thread polling here.
class MidiTake {
    struct Release {void operator()(RustMidiTake *p) const noexcept {relay_take_destroy(p);}};
    std::unique_ptr<RustMidiTake,Release> handle;
    MidiTakeView view() const noexcept {
        return handle?relay_take_view(handle.get()):MidiTakeView{};
    }
public:
    bool begin(double rate,unsigned bpm,uint64_t startFrame){
        handle.reset(relay_take_create(rate,bpm,startFrame));
        return bool(handle);
    }
    // Render thread, after begin succeeds. Use absolute transport frames.
    void beginFrame(uint64_t frame) noexcept {relay_take_begin_frame(handle.get(),frame);}
    void push(uint64_t frame,uint32_t source,uint32_t word) noexcept {
        relay_take_push(handle.get(),frame,source,word);
    }
    void disconnect(uint64_t frame,uint64_t mask) noexcept {
        relay_take_disconnect(handle.get(),frame,mask);
    }
    void panic(uint64_t frame) noexcept {disconnect(frame,UINT64_MAX);}

    // Control thread. Before finish, count is the number of note-on events.
    // Afterwards notes is the normalized clip data until reset or destruction.
    bool finish(uint64_t endFrame){return handle&&relay_take_finish(handle.get(),endFrame);}
    uint32_t startTick() const noexcept {return view().start;}
    uint32_t count() const noexcept {return view().count;}
    uint32_t merged() const noexcept {return view().merged;}
    uint32_t trimmed() const noexcept {return view().trimmed;}
    bool overflow() const noexcept {return view().overflow;}
    const MidiTakeNote *notes() const noexcept {return view().notes;}
};
