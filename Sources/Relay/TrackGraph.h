#pragma once
#include "RoutePlan.h"
#include <array>
#include <atomic>
#include <memory>

// Track objects stay at stable addresses. Only append can overlap a callback.
// Control takes exclusive render access for swap, move and removal.
struct TrackSignal {const float *left,*right;float gain,pan;bool mute;};
struct RustGraph;
extern "C" {
 RustGraph *relay_graph_create();
 void relay_graph_destroy(RustGraph *);
 unsigned relay_graph_count(const RustGraph *);
 Track *relay_graph_track(const RustGraph *,unsigned);
 bool relay_graph_append(const RustGraph *,Track *,void (*)(Track *));
 bool relay_graph_move(RustGraph *,unsigned,unsigned);
 Track *relay_graph_remove(RustGraph *,unsigned);
 RelayPeaks relay_graph_render(const RustGraph *,RustRoutes *,const TransportPlan *,double,const bool *,void *,size_t,float *,float *,
                          unsigned (*)(void *,Track *const *,unsigned),
                          TrackSignal (*)(void *,Track *,const float *,const float *),void (*)(Track *,RelayPeaks));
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
    RelayPeaks render(Block &block,RoutePlan &routes,unsigned frames,float *left,float *right) const {
        return relay_graph_render(graph,routes.get(),&block.plan,rate,&block.panic,&block,frames,left,right,
            [](void *ctx,Track *const *nodes,unsigned count) noexcept {
                return static_cast<Block *>(ctx)->prepare(nodes,count);
            },
            [](void *ctx,Track *track,const float *l,const float *r) noexcept {
                return static_cast<Block *>(ctx)->source(*track,l,r);
            },
            [](Track *track,RelayPeaks p) noexcept {track->mix.publishPeaks(p.left,p.right);});
    }
};

static RouteNode routeNode(const Track &track,unsigned inserts,unsigned source){
 require(source<=UINT_MAX-inserts,@"Source and insert latency exceeds supported range");
 return {track.port.id,source+inserts,track.isReturn};
}
static RouteNode routeNode(const Track &track){
 return routeNode(track,track.chain.latency(),track.instrument.latency());
}
static std::vector<RouteNode> routeNodes(const TrackGraph &graph){
 std::vector<RouteNode> nodes;
 nodes.reserve(graph.size());
 for(unsigned i=0;i<graph.size();++i)nodes.push_back(routeNode(*graph[i]));
 return nodes;
}
static RoutePlan prepareRoutes(RelayProject *project,const TrackGraph &graph,unsigned changedIndex=UINT_MAX,unsigned changedLatency=0){
 auto nodes=routeNodes(graph);
 if(changedIndex!=UINT_MAX){
  require(changedIndex<nodes.size(),@"Unknown track for compensation");
  auto &track=*graph[changedIndex];
  nodes[changedIndex]=routeNode(track,changedLatency,track.instrument.latency());
 }
 return prepareRoutes(project,nodes);
}
