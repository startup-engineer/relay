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
