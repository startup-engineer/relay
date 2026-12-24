// Numeric tick probes for native lookback, callback jitter and restart behavior.
#include "../../Sources/Relay/Scheduler.h"
#include <iostream>
int main(){
    MidiClock clock;
    clock.framesPerTick=48000.*1e-9*31250/3;
    Scheduler queue;
    struct Probe { uint64_t host,now; unsigned n; };
    for (auto [presentation,now,n] : {
            Probe{3000,2500,100}, Probe{3200,2810,64},
            Probe{3332,2900,32}, Probe{6000,5300,100},
            Probe{5000,4200,64}, Probe{0,4096,32}}) {
        auto block=clock.block(presentation,now,n);
        std::cout<<presentation<<' '<<now<<' '<<n<<' ';
        uint64_t times[]={block.start+10,block.start-5,block.start+1,block.start+2*n-2};
        for(unsigned i=0;i<4;++i){
            std::cout<<times[i]<<' ';
            queue.push(i,times[i]);
        }
        queue.dispatch(block,[](MidiEvent e,unsigned offset){std::cout<<e.word<<' '<<offset<<' ';});
        std::cout<<'\n';
    }
}
