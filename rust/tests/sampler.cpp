// Feed the numeric fixture from tests/sampler.cpp to the shipping renderer.
// No files, devices, clock, or playback. Emit only test inputs and assertions.
#include "../../Sources/Relay/Sampler.h"
#include <iostream>
#include <random>
#include <iomanip>
int main() {
    SliceMap map;
    if (!map.divide(4)) return 1;
    Sampler sampler;
    sampler.publish(map);
    float pcm[256];
    for(unsigned i=0;i<256;++i)pcm[i]=float(int(i%13)-6)/7;
    std::mt19937 random(761);
    std::cout << std::setprecision(9);
    for (unsigned start=0;start<1024;){
        unsigned n=std::min(1024-start,1+unsigned(random()%113));
        sampler.choke=bool(random()%2);
        std::cout << n << ' ' << sampler.choke.load() << '\n';
        for(unsigned i=0;i<n;++i){
            unsigned events=random()%4;
            std::cout << events << '\n';
            for(unsigned j=0;j<events;++j){
                unsigned key=48+random()%4,velocity=random()%128;
                bool gated=random()%2;
                if(gated){
                    if(random()%2)velocity=0;
                    sampler.sequence(key,velocity,i);
                }else sampler.midi(144,key,velocity,i);
                std::cout << key << ' ' << velocity << ' ' << gated << '\n';
            }
        }
        float left[113]{},right[113]{};
        sampler.render(pcm,128,left,right,n,5);
        std::cout << sampler.activeMask.load() << ' ' << sampler.activeVoices.load()
                  << ' ' << sampler.cursor.load() << ' ' << sampler.idle() << '\n';
        for(unsigned i=0;i<n;++i)std::cout<<left[i]<<' '<<right[i]<<'\n';
        start+=n;
    }
}
