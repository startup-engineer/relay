#pragma once
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include "LiveSampler.h"
#include <memory>

struct SliceMap {
    static constexpr unsigned limit=32;
    unsigned root=48, count=1;
    // Normalized positions survive device sample-rate changes.
    std::array<double,limit+1> edge{0,1};

    bool valid(unsigned frames) const {
        if (!count || count>limit || root>128-count || edge[0]!=0 || edge[count]!=1) return false;
        for (unsigned i=1;i<=count;i++)
            if (!std::isfinite(edge[i]) || edge[i]<=edge[i-1] || edge[i]>1 ||
                boundary(i,frames)<=boundary(i-1,frames)) return false;
        return true;
    }
    unsigned boundary(unsigned i,unsigned frames) const {
        return unsigned(std::round(edge[i]*frames));
    }
    bool divide(unsigned n) {
        if (!n || n>limit || root>128-n) return false;
        count=n;
        for (unsigned i=0;i<=n;i++) edge[i]=double(i)/n;
        return true;
    }
    unsigned slice(double position) const {
        unsigned i=0;
        while (i+1<count && edge[i+1]<=position) ++i;
        return i;
    }
    bool split(double x) {
        if (count==limit || root+count>=128 || !(x>0 && x<1)) return false;
        unsigned i=slice(x)+1;
        if (x==edge[i-1]) return false;
        std::move_backward(edge.begin()+i,edge.begin()+count+1,edge.begin()+count+2);
        edge[i]=x; ++count;
        return true;
    }
    bool erase(unsigned i) {
        if (!i || i>=count) return false;
        std::move(edge.begin()+i+1,edge.begin()+count+1,edge.begin()+i);
        --count;
        return true;
    }
};

// Single writer and reader own one slot each. The third slot carries the
// newest complete edit. An exchange transfers ownership at the block boundary.
class Sampler {
    SliceMap maps[3];
    static constexpr unsigned dirty=4;
    unsigned writer=1, reader=0;
    std::atomic<unsigned> middle{2};
    using Hit=LiveHit;
    std::unique_ptr<LiveSampler,decltype(&relay_sampler_destroy)> live{relay_sampler_create(),relay_sampler_destroy};
    static constexpr unsigned capacity=6144; // matches rust/src/sampler.rs MAX_HITS
    Hit hits[capacity];
    unsigned pending=0;
    std::atomic<int> audition{-1};
    std::atomic<bool> silence{false};

    bool tailPending=false;
public:
    std::atomic<bool> choke{false};
    std::atomic<unsigned> activeMask{0},triggerCount{0};
    std::atomic<int> lastSlice{-1},lastKey{-1};
    std::atomic<unsigned> cursor{0};
    std::atomic<unsigned> activeVoices{0};

    void publish(const SliceMap &map) {
        maps[writer]=map;
        writer=middle.exchange(writer|dirty)&~dirty;
    }
    void preview(unsigned i) {audition=int(i);}
    void stop() {silence=true;audition=-1;}
    enum class Gate : uint32_t { Sequence=1, Replay=2 };
    void sequence(unsigned key,unsigned velocity,unsigned offset,Gate owner=Gate::Sequence) {
        if(pending<capacity)hits[pending++]={offset,key,velocity,uint32_t(owner)};
        else stop();
    }
    void midi(unsigned status,unsigned key,unsigned velocity,unsigned offset) {
        if ((status>>4)==11 && (key==120 || key==123)) {
            if (pending<capacity) hits[pending++]={offset,0,0};
            else stop();
        }
        if ((status>>4)==9 && velocity && pending<capacity) {
            lastKey=int(key);
            hits[pending++]={offset,key,velocity};
        }
    }
    // Audio thread only, after both MIDI sources have dispatched for this block.
    bool idle() const {
        return !pending&&!tailPending&&!activeMask.load()&&audition.load()<0
            &&!silence.load()&&!(middle.load()&dirty);
    }
    // Add one-shots to the optional full loop. Note-off leaves the hit intact.
    void render(const float *pcm,unsigned length,float *l,float *r,unsigned n,unsigned fade) {
        const bool edited=middle.load()&dirty;
        if (edited) reader=middle.exchange(reader)&~dirty;
        const bool reset=silence.exchange(false)||edited;
        const auto &map=maps[reader];
        auto state=relay_sampler_render(live.get(),pcm,length,l,r,n,fade,map.edge.data(),
            map.count,map.root,hits,pending,audition.exchange(-1),reset,choke.load());
        pending=0;
        if(state.triggers){lastSlice=int(state.lastSlice);triggerCount+=state.triggers;}
        cursor=state.cursor;
        activeVoices=state.voices;
        activeMask=state.mask;
        tailPending=state.tails;
    }
};
