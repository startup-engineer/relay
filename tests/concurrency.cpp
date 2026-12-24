#include "../Sources/Relay/Capture.h"
#include "../Sources/Relay/RenderAccess.h"
#include "../Sources/Relay/Midi.h"
#include <cassert>
#include <thread>
#include <cstdio>

int main(){
    RenderAccess access;
    {
        RenderAccess::Claim control(access);
        assert(control);
        std::thread callback([&]{
            for(int i=0;i<10000;i++){
                RenderAccess::Claim render(access);
                assert(!render);
            }
        });
        callback.join();
        assert(!RenderAccess::Claim(access));
    }
    assert(RenderAccess::Claim(access));
    puts("PASS: render access remains exclusive across 10000 concurrent callback attempts");
    // An independent source stays held across many lifetimes of slot 63.
    MidiRouter router;
    MidiEndpoint destination(1);
    router.selected=1;
    auto render=[&] {
        router.render({0,1,64},1,[&](unsigned)->MidiEndpoint&{return destination;},
                      [](unsigned,unsigned,unsigned,unsigned,unsigned){return 0;});
    };
    router.receive(0x20903c40,0,0);
    render();
    std::atomic<bool> done{false};
    std::thread reconnect([&]{
        for(unsigned i=0;i<512;++i){
            auto old=router.sourceToken(63);
            router.receive(0x20903d40,0,old);
            router.receive(0x20b0407f,0,old);
            router.disconnect(63);
            router.receive(0x20803d00,0,old);
        }
        done=true;
    });
    while(!done)render();
    reconnect.join();
    render();
    assert(router.held==1&&!destination.pedals[0][0]);
    router.receive(0x20803c00,0,0);
    render();
    assert(destination.on==destination.off&&!router.held&&!router.drops&&!router.resets&&!router.unmatched);
    puts("PASS: concurrent reconnect preserves other controllers and releases retired sources");

    CaptureRing ring;
    ring.configure(256);
    float left[64]{},right[64]{},out[128];
    ring.append(left,right,64);
    for(int i=0;i<4;i++)ring.append(left,right,64);
    assert(!ring.read(64,64,out));
    ring.reset();

    Scheduler queue;
    constexpr unsigned total=100000;
    std::atomic<unsigned> seen{0};
    std::thread producer([&]{
        for(unsigned i=0;i<total;i++){
            while(i-seen.load()>512)std::this_thread::yield();
            float l=float(i),r=-l;
            ring.append(&l,&r,1);
            queue.push(i);
        }
    });
    unsigned reads=0;
    while(seen<total){
        queue.dispatch({0,1,64},[&](MidiEvent e,unsigned){
            assert(e.word==seen.load()); ++seen;
        });
        auto end=ring.frames.load();
        if(end>=64 && ring.read(end,64,out)){
            ++reads;
            for(int i=0;i<64;i++) {
                assert(out[2*i]==float(end-64+i));
                assert(out[2*i+1]==-out[2*i]);
            }
        }
    }
    producer.join();
    assert(reads&&queue.drops==0&&seen==total);
    puts("PASS: 100000 ordered concurrent events, coherent stereo reads and overrun rejection");
}
