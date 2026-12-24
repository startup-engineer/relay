#pragma once
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#ifdef RELAY_RUST
#include "LiveSampler.h"
#include <memory>
#endif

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
#ifdef RELAY_RUST
    using Hit=LiveHit;
    std::unique_ptr<LiveSampler,decltype(&relay_sampler_destroy)> live{relay_sampler_create(),relay_sampler_destroy};
#else
    struct Hit { unsigned frame,key,velocity; bool sequenced=false; };
#endif
    Hit hits[4096];
    unsigned pending=0;
    std::atomic<int> audition{-1};
    std::atomic<bool> silence{false};

    bool tailPending=false;
#ifndef RELAY_RUST
    struct Voice { unsigned begin=0,pos=0,end=0,slice=0; float gain=0; uint64_t age=0; unsigned release=0; bool sequenced=false; };
    Voice voices[16];
    uint64_t serial=0;
    bool exclusive=false; // Audio-thread copy, stable for one block.
    void releaseOthers(unsigned fade,uint64_t keep=0) {
        for (auto &v:voices) {
            if (v.pos>=v.end || v.age==keep || v.release) continue;
            // Unrendered simultaneous hits have no waveform to fade.
            if (!fade || v.pos==v.begin) v={};
            else v.release=fade;
        }
    }
    void trigger(unsigned slice,unsigned velocity,unsigned length,unsigned fade,bool sequenced=false) {
        const auto &map=maps[reader];
        if (slice>=map.count) return;
        if (exclusive) releaseOthers(fade);
        auto *slot=&voices[0];
        for (auto &v:voices) {
            if (v.pos>=v.end) {slot=&v;break;}
            if (v.age<slot->age) slot=&v;
        }
        unsigned start=map.boundary(slice,length);
        *slot={start,start,map.boundary(slice+1,length),slice,velocity/127.f,++serial,0,sequenced};
        lastSlice=int(slice);
        ++triggerCount;
    }
    void resetVoices() {
        for(auto &v:voices) v={};
        tailPending=false;
        activeMask=0;
        activeVoices=0;
    }
    void applyHit(Hit hit,unsigned length,unsigned fade) {
        auto slice=hit.key-maps[reader].root;
        if(hit.velocity)trigger(slice,hit.velocity,length,fade,hit.sequenced);
        else if(!hit.sequenced)resetVoices();
        else for(auto &v:voices){
            if(!v.sequenced||v.slice!=slice||v.release)continue;
            if(fade)v.release=fade;
            else v={};
        }
    }

    // No triggers between these boundaries. Visit each voice once per span,
    // preserving summation order and the release envelope across callbacks.
    void mixSpan(const float *pcm,float *l,float *r,unsigned frames,unsigned fade) {
        for(auto &v:voices){
            if(v.pos>=v.end)continue;
            unsigned count=std::min(frames,v.end-v.pos);
            if(v.release)count=std::min(count,v.release);
            unsigned ramp=std::min(fade,(v.end-v.begin)/2);
            for(unsigned i=0;i<count;++i){
                unsigned pos=v.pos+i;
                unsigned dist=std::min(pos-v.begin,v.end-1-pos);
                float gain=v.gain*(dist<ramp?float(dist+1)/(ramp+1):1.f);
                if(v.release)gain*=float(v.release-i)/(fade+1);
                l[i]+=pcm[2*pos]*gain;
                r[i]+=pcm[2*pos+1]*gain;
            }
            v.pos+=count;
            if(v.release){
                v.release-=count;
                if(!v.release)v={};
            }
        }
    }
#endif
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
    void sequence(unsigned key,unsigned velocity,unsigned offset) {
        if(pending<4096)hits[pending++]={offset,key,velocity,true};
        else stop();
    }
    void midi(unsigned status,unsigned key,unsigned velocity,unsigned offset) {
        if ((status>>4)==11 && (key==120 || key==123)) {
            if (pending<4096) hits[pending++]={offset,0,0};
            else stop();
        }
        if ((status>>4)==9 && velocity && pending<4096) {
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
#ifdef RELAY_RUST
        const auto &map=maps[reader];
        auto state=relay_sampler_render(live.get(),pcm,length,l,r,n,fade,map.edge.data(),
            map.count,map.root,hits,pending,audition.exchange(-1),reset,choke.load());
        pending=0;
        if(state.triggers){lastSlice=int(state.lastSlice);triggerCount+=state.triggers;}
        cursor=state.cursor;
        activeVoices=state.voices;
        activeMask=state.mask;
        tailPending=state.tails;
#else
        if (reset) resetVoices();
        bool enabled=choke.load();
        if (enabled && !exclusive) {
            uint64_t newest=0;
            for (const auto &v:voices)
                if (v.pos<v.end && !v.release) newest=std::max(newest,v.age);
            releaseOthers(fade,newest);
        }
        exclusive=enabled;
        int previewIndex=audition.exchange(-1);
        if (previewIndex>=0) trigger(unsigned(previewIndex),100,length,fade);
        if (!pending && previewIndex<0 && !tailPending && !activeMask.load()) return;
        unsigned frame=0;
        for(unsigned i=0;i<pending&&hits[i].frame<n;++i){
            unsigned next=std::max(frame,hits[i].frame);
            if(next>frame)mixSpan(pcm,l+frame,r+frame,next-frame,fade);
            applyHit(hits[i],length,fade);
            frame=next;
        }
        if(frame<n)mixSpan(pcm,l+frame,r+frame,n-frame,fade);
        pending=0;
        unsigned mask=0,head=0,active=0;
        tailPending=false;
        uint64_t newest=0;
        for(auto &v:voices) if(v.pos<v.end) {
            if (v.release) {tailPending=true;continue;}
            ++active;
            mask|=1u<<v.slice;
            if (v.age>newest) {head=v.pos;newest=v.age;}
        }
        cursor=head;
        activeVoices=active;
        activeMask=mask;
#endif
    }
};
