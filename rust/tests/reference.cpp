// Run the shipping headers in isolation, with no audio devices or host process.
#include "../../Sources/Relay/Transport.h"
#include <iostream>
int main() {
    Transport t;
    for (unsigned i = 0; i < 1024; ++i) {
        switch (i % 6) {
            case 0: t.play(); break;
            case 2: t.pause(); break;
            case 3: t.stop(); t.play(); break;
            case 5: t.setTempo(30 + i % 271); break;
        }
        auto b = t.advance(1 + i % 512, 1000);
        std::cout << b.start << ' ' << b.running << ' ' << b.rewind << ' ' << b.bpm
                  << ' ' << t.position() << ' ' << t.displayFrame(1050, 0.5) << '\n';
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
}
