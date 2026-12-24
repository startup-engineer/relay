#pragma once
#include <array>
#include <atomic>
#include <memory>

// Track objects stay at stable addresses. Only append can overlap a callback.
// Control takes exclusive render access for swap, move and removal.
struct TrackSignal {const float *left,*right;float gain,pan;};
#ifdef RELAY_RUST
struct RustGraph;
extern "C" {
 RustGraph *relay_graph_create();
 void relay_graph_destroy(RustGraph *);
 unsigned relay_graph_count(const RustGraph *);
 Track *relay_graph_track(const RustGraph *,unsigned);
 bool relay_graph_append(const RustGraph *,Track *,void (*)(Track *));
 bool relay_graph_move(RustGraph *,unsigned,unsigned);
 Track *relay_graph_remove(RustGraph *,unsigned);
 RelayPeaks relay_graph_render(const RustGraph *,void *,size_t,float *,float *,
                          unsigned (*)(void *,Track *const *,unsigned),
                          TrackSignal (*)(void *,Track *),void (*)(Track *,RelayPeaks));
}

class TrackGraph {
    RustGraph *graph=relay_graph_create();
public:
    TrackGraph()=default;
    TrackGraph(const TrackGraph &)=delete;
    TrackGraph &operator=(const TrackGraph &)=delete;
    ~TrackGraph(){relay_graph_destroy(graph);}
    unsigned size() const {return relay_graph_count(graph);}
    Track *operator[](unsigned i) const {return relay_graph_track(graph,i);}
    void append(std::unique_ptr<Track> track){
        require(relay_graph_append(graph,track.get(),[](Track *v){delete v;}),@"Invalid graph insertion");
        track.release();
    }
    void swap(TrackGraph &other){std::swap(graph,other.graph);}
    void move(unsigned from,unsigned to){
        require(relay_graph_move(graph,from,to),@"Invalid graph move");
    }
    std::unique_ptr<Track> remove(unsigned i){
        return std::unique_ptr<Track>(relay_graph_remove(graph,i));
    }
    template<class Block>
    RelayPeaks render(Block &block,unsigned frames,float *left,float *right) const {
        return relay_graph_render(graph,&block,frames,left,right,
            [](void *ctx,Track *const *nodes,unsigned count) noexcept {
                return static_cast<Block *>(ctx)->prepare(nodes,count);
            },
            [](void *ctx,Track *track) noexcept {
                return static_cast<Block *>(ctx)->source(*track);
            },
            [](Track *track,RelayPeaks p) noexcept {track->mix.publishPeaks(p.left,p.right);});
    }
};
#else
class TrackGraph {
    std::array<std::unique_ptr<Track>,32> tracks;
    std::atomic<unsigned> count{0};
public:
    unsigned size() const {return count.load(std::memory_order_acquire);}
    Track *operator[](unsigned i) const {return tracks[i].get();}
    void append(std::unique_ptr<Track> track){
        unsigned i=size();
        require(track&&i<tracks.size(),@"Invalid graph insertion");
        tracks[i]=std::move(track);
        count.store(i+1,std::memory_order_release);
    }
    void swap(TrackGraph &other){
        tracks.swap(other.tracks);
        unsigned old=size();count=other.size();other.count=old;
    }
    void move(unsigned from,unsigned to){
        while(from!=to){
            unsigned next=from<to?from+1:from-1;
            tracks[from].swap(tracks[next]);
            from=next;
        }
    }
    std::unique_ptr<Track> remove(unsigned i){
        auto retired=std::move(tracks[i]);
        unsigned n=size();
        for(unsigned j=i;j+1<n;++j)tracks[j]=std::move(tracks[j+1]);
        count=n-1;
        return retired;
    }
};
#endif
