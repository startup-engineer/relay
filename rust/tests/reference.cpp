// Run the shipping headers in isolation, with no audio devices or host process.
#include "../../Sources/Relay/Clip.h"
#include <iostream>
int main() {
    Transport t;
    for (unsigned i = 0; i < 1024; ++i) {
        switch (i % 6) {
            case 0: t.play(); break;
            case 2: t.pause(); break;
            case 3: if (i%12==3) t.stop(); t.play(); break;
            case 5: t.setTempo(30 + i % 271); break;
        }
        const uint64_t host=1000+1024*i;
        std::cout << unsigned(t.mode()) << ' ' << t.position() << ' ' << t.displayFrame(host, 0.5) << '\n';
        auto b = t.advance(1 + i % 512, host);
        std::cout << b.start << ' ' << b.running << ' ' << b.rewind << ' ' << b.bpm
                  << ' ' << t.position() << ' ' << t.displayFrame(host+50, 0.5)
                  << ' ' << t.displayFrame(host-100, 0.5) << '\n';
    }
    for (double rate : {8000.,44100.,48000.,192000.})
        for (double bpm : {30.,134.,137.,300.}) {
            BeatClock c{rate,bpm};
            for (uint64_t tick : {0u,1u,959u,960u,3840u,56789123u}) {
                auto f = c.frame(tick);
                for (uint64_t frame : {f ? f-1 : f, f, f+1}) {
                    auto p = c.position(frame);
                    std::cout << f << ' ' << c.lower(frame) << ' ' << p.bar << ' '
                              << p.beat << ' ' << p.tick << ' ' << c.snap(tick,120) << '\n';
                }
            }
        }
    // Reuse the silent key-zero edge fixture from tests/clip.cpp.
    Clip fixture;
    if (!fixture.add(0, fixture.length, 0, 1) || !fixture.compile()) return 1;
    for (double rate : {8000.,44100.,48000.,192000.}) {
        BeatClock clock{rate,137};
        ClipPlayer player;
        player.publish(fixture);
        uint64_t start=0;
        auto send=[&](unsigned key,unsigned velocity,unsigned offset) {
            std::cout << start << ' ' << key << ' ' << velocity << ' ' << offset << '\n';
        };
        while(start < clock.frame(8*fixture.length)+1) {
            player.begin({start,true,false,137},rate,false,send);
            player.until(23,send);
            player.until(257,send);
            start+=257;
        }
        player.publish(Clip{});
        player.begin({start,true,false,137},rate,false,send);
        player.until(257,send);
    }
}
