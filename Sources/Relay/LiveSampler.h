#pragma once
#include <cstdint>

struct LiveHit {
    uint32_t frame,key,velocity,sequenced=0;
};
struct LiveState {
    uint32_t mask,voices,cursor,tails,triggers,lastSlice;
};
struct LiveSampler;
extern "C" {
    LiveSampler *relay_sampler_create();
    void relay_sampler_destroy(LiveSampler *);
    LiveState relay_sampler_render(LiveSampler *, const float *pcm, unsigned length,
        float *left, float *right, unsigned frames, unsigned fade, const double *edges,
        unsigned count,unsigned root,const LiveHit *,unsigned pending,
        int preview,bool reset,bool choke);
    unsigned relay_source(const float *pcm,unsigned length,uint64_t start,
                        float *left,float *right,unsigned frames);
}
static_assert(sizeof(LiveHit)==16 && sizeof(LiveState)==24);
