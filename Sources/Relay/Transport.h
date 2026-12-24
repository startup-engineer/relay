#pragma once
#include "BeatClock.h"
#include <atomic>
#include <algorithm>
#include <cstdint>

#ifdef RELAY_RUST
#include "LiveTransport.h"
#else
// One control thread, one audio thread. A generation preserves a stop/rewind
// even if Play is requested again before the next callback.
class Transport {
public:
    enum class Mode : uint64_t { Stopped, Playing, Paused };
private:
    // One writer publishes the entire command. A render callback may still
    // finish a prior command, but cannot change the requested mode.
    static constexpr uint64_t modeMask=3, tempoShift=2, epochShift=11;
    static constexpr uint64_t epochStep=1ull<<epochShift;
    // Match Rust's atomic command layout: 11 control, 36 frame, 17 serial bits.
    static constexpr uint64_t serialStep=epochStep<<36,maxFrame=(1ull<<36)-1;
    static constexpr uint64_t origin(uint64_t word){return (word>>epochShift)&maxFrame;}
    static constexpr unsigned tempo(uint64_t word){return unsigned(word>>tempoShift)&511;}
    static constexpr Mode decode(uint64_t word){return Mode(word&modeMask);}
    std::atomic<uint64_t> request{120u<<tempoShift};
    std::atomic<uint64_t> presentedEpoch{0};
    void relocate(unsigned bpm,uint64_t frame=0,Mode mode=Mode::Stopped){
        auto next=(request.load()&~(serialStep-1))+serialStep;
        request.store(next|(frame<<epochShift)|(uint64_t(bpm)<<tempoShift)|uint64_t(mode));
    }
    uint64_t generation=0, cursor=0;
    bool wasRunning=false;
    std::atomic<uint64_t> visible{0},runStart{0};
    // Publish the DAC presentation time together with its transport frame.
    // Only the UI may retry a read. The audio thread never waits on drawing.
    std::atomic<uint64_t> sequence{0},hostTime{0},firstFrame{0};
public:
    unsigned bpm() const {return tempo(request.load());}
    static bool validTempo(unsigned value){return value>=30&&value<=300;}
    bool setTempo(unsigned value) {
        if(!validTempo(value))return false;
        if(value!=bpm())relocate(value);
        return true;
    }
    struct Block { uint64_t start; bool running, rewind; unsigned bpm; };

    Mode mode() const {return decode(request.load());}
    void play() {request.store((request.load()&~modeMask)|uint64_t(Mode::Playing));}
    void pause() {
        auto word=request.load();
        if(decode(word)==Mode::Playing)
            request.store((word&~modeMask)|uint64_t(Mode::Paused));
    }
    bool seek(uint64_t frame){
        if(frame>maxFrame)return false;
        relocate(bpm(),frame,mode());return true;
    }
    void stop() {relocate(bpm());}
    bool running() const {return mode()==Mode::Playing;}
    uint64_t position() const {
        // The new origin is effective even before the next audio callback.
        if(presentedEpoch.load()!=(request.load()>>epochShift))return origin(request.load());
        return visible.load();
    }

    double displayFrame(uint64_t target,double framesPerHostTick) const {
        for(int attempt=0;attempt<3;++attempt){
            auto stamp=sequence.load();
            if(stamp&1)continue;
            auto host=hostTime.load(),first=firstFrame.load(),end=visible.load(),floor=runStart.load();
            auto epoch=presentedEpoch.load();
            if(sequence.load()!=stamp)continue;
            if(epoch!=(request.load()>>epochShift))return origin(request.load());
            if(!host||!target||first==end)return double(end);
            double delta=target>=host?double(target-host):-double(host-target);
            // Never advance beyond rendered audio if output stalls.
            return std::clamp(first+delta*framesPerHostTick,double(floor),double(end));
        }
        return double(position());
    }

    Block advance(unsigned frames,uint64_t presentation=0) {
        const auto command=request.load();
        const auto speed=tempo(command);
        bool rewind=(command>>epochShift)!=generation;
        if(rewind) {generation=command>>epochShift; cursor=origin(command);}
        Block block{cursor,decode(command)==Mode::Playing,rewind,speed};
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
        if(rewind)presentedEpoch.store(generation);
        ++sequence;
        return block;
    }
};
#endif
