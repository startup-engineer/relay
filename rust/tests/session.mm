// Exercise the shipping in-memory mix callback without launching a host.
#define main hostEntry
#include "../../Sources/Relay/main.mm"
#undef main
#include <iostream>
#include <iomanip>
int main() { @autoreleasepool {
    rate=8000;
    engine.transport.setTempo(300);
    Clip fixture;
    if (!fixture.add(0,fixture.length,0,1) || !fixture.compile()) return 1;
    for (unsigned i=0;i<2;++i) {
        auto &v=engine.voices[i];
        v=std::make_unique<Track>(i+1);
        v->sampler=std::make_unique<Sampler>();
        v->mix.gain=.5;
        if (i==0) {
            // Reuse the full-bar key-zero boundary fixture from tests/clip.cpp.
            v->sample.pcm.assign(2*8000,1.f);
            v->slices.root=0;
            v->sampler->publish(v->slices);
            v->player.publish(fixture);
            v->mix.pan=-1;
        } else {
            v->sample.pcm={1,-1,2,-2,3,-3};
            v->playing=true;
            v->mix.pan=1;
        }
    }
    engine.published=2;
    std::cout << std::setprecision(9);
    float left[8192],right[8192];
    struct { UInt32 count; AudioBuffer channels[2]; } io={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
    for (unsigned i=0;i<11;++i) {
        switch(i) {
            case 0: case 2: engine.transport.play(); break;
            case 1: engine.transport.pause(); break;
            case 4: engine.voices[0]->player.publish(Clip{}); break;
            case 5: engine.voices[0]->player.publish(fixture); break;
            case 6: engine.transport.stop();engine.transport.play();break;
            case 7: engine.voices[0]->mix.solo=true;break;
            case 8: engine.voices[0]->mix.solo=false;engine.transport.setTempo(137);break;
            case 9: engine.transport.play();break;
            case 10: engine.transport.stop();break;
        }
        unsigned n=i==3?8192:17;
        if(engine.mixTracks(nullptr,nullptr,n,reinterpret_cast<AudioBufferList*>(&io))) return 2;
        std::cout << engine.transport.position() << ' ' << engine.masterPeak.load() << ' '
                  << engine.voices[0]->sampler->activeVoices.load() << '\n';
        for (unsigned j=0;j<n;++j)std::cout << left[j] << ' ' << right[j] << '\n';
    }
    engine.shutdown();
}}
