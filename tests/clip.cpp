#include "../Sources/Relay/Timeline.h"
#include "../Sources/Relay/Clip.h"
#include "../Sources/Relay/TakeCapture.h"
#include "../Sources/Relay/Sampler.h"
#include <cassert>
#include <thread>
#include <cstdio>
static void recordedLoop(){
    // At 48 kHz/120 BPM each tick spans 25 frames. One block crosses
    // the loop twice, another lands exactly on its exclusive end.
    TakeCapture capture;
    assert(capture.tape.begin(48000,120,0));
    assert(capture.tape.setLoop(240,480));
    Transport transport;
    assert(transport.setTempo(120)&&transport.setLoop(6000,12000));
    assert(transport.playFrom(11750));
    auto first=capture.block(transport.plan(6500),6500);
    assert(first.owner&&first.frame==11750&&capture.pass==3);
    first.event(0,144,61,96,0);
    first.event(0,128,61,0,6250);
    auto next=capture.block(transport.plan(5750),5750);
    assert(next.owner&&next.frame==18250&&capture.pass==3);
    next.event(0,144,62,97,25);
    capture.report();
    assert(!capture.failed&&capture.strikes==2&&capture.endFrame==24000);
    auto &t=capture.tape;
    assert(t.finish(capture.endFrame));
    assert(t.startTick()==470&&t.lengthTicks()==490&&t.passes()==3);
    assert(t.notes()[0].tick==0&&t.notes()[0].duration==250);
    assert(t.notes()[1].tick==261&&t.notes()[1].duration==229);
    TakeCapture changed;
    assert(changed.tape.begin(48000,120,0)&&changed.tape.setLoop(240,480));
    assert(changed.block(transport.plan(128),128).owner);
    transport.clearLoop();
    assert(!changed.block(transport.plan(128),128).owner&&changed.failed);
    puts("PASS: unrolled MIDI tape across interior and exact callback wraps");
}
static void recordedClip(){
    recordedLoop();
    MidiTake take;
    assert(!take.begin(48000,0,0));
    assert(take.begin(48000,120,0));
    take.beginFrame(250);
    take.push(275,0,0x903c70);
    take.push(300,1,0x903d60);
    take.disconnect(325,1u<<1);
    take.panic(350);
    assert(!take.overflow()&&take.count()==2&&!take.notes());
    assert(take.finish(375)&&take.startTick()==10&&take.count()==2);
    assert(!take.merged()&&!take.trimmed());
    auto notes=take.notes();
    assert(notes[0].tick==1&&notes[0].duration==3&&notes[0].velocity==112);
    assert(notes[1].tick==2&&notes[1].duration==1&&notes[1].key==61);
    Clip clip;
    clip.notes.assign(notes,notes+take.count());
    clip.size=take.count();
    assert(clip.compile());
    assert(take.begin(44100,137,1)&&!take.count());
}
int main(){
    recordedClip();
    Transport transport;
    assert(transport.seek(12345)&&!transport.running()&&transport.position()==12345);
    assert(transport.displayFrame(42,1)==12345);
    transport.play();
    auto jump=transport.advance(128,100);
    assert(jump.rewind&&jump.start==12345&&jump.running);
    assert(transport.seek(12345)&&transport.running());
    jump=transport.advance(128,200);
    assert(jump.rewind&&jump.start==12345&&transport.displayFrame(100,1)==12345);
    transport.pause();
    assert(transport.seek(555)&&transport.seek(777));
    jump=transport.advance(128);
    assert(jump.rewind&&!jump.running&&jump.start==777&&transport.position()==777);
    assert(!transport.seek(UINT64_MAX)&&transport.position()==777);
    transport.play();
    assert(transport.advance(128).start==777);
    transport.stop();transport.play();
    assert(transport.advance(128).start==0);
    auto page=Timeline::at(10*BeatClock::bar);
    assert(page.first==8*BeatClock::bar&&page.fraction(12*BeatClock::bar)==.5);
    Timeline full{0,20*BeatClock::bar};
    double maximum=256*BeatClock::bar;
    assert(full.division()==2*BeatClock::bar);
    auto detail=full.zoom(4,.75,maximum);
    assert(detail.duration==5*BeatClock::bar&&detail.fraction(15*BeatClock::bar)==.75);
    assert(detail.zoom(.25,.75,maximum).first==0);
    auto beat=detail.zoom(100,.5,maximum);
    assert(beat.duration==BeatClock::ppq&&beat.division()==BeatClock::ppq/4);
    assert(beat.zoom(.0001,.5,maximum).duration==maximum);
    int repeats=0;
    page.cycles(3*BeatClock::bar,true,[&](double t){assert(t==(6+3*repeats++)*BeatClock::bar);});
    assert(repeats==4);
    page.cycles(8*BeatClock::bar,false,[](double){assert(false);});
    page.cycles(16*BeatClock::bar,false,[](double t){assert(t==0);});
    Clip c;
    assert(!c.add(0,0,0,1)&&!c.add(0,1,128,1));
    assert(c.add(0,c.length,0,1)&&c.compile());
    Clip overlap=c;
    assert(overlap.add(1,1,0,1)&&!overlap.compile());
    for(double rate:{8000.,44100.,48000.,192000.}){
        BeatClock clock{rate,137};
        ClipPlayer player;player.publish(c);
        uint64_t start=0;
        unsigned events=0;
        auto send=[&](unsigned key,unsigned velocity,unsigned offset){
            assert(!key&&offset<257&&velocity==1-events%2);
            assert(start+offset==clock.frame(uint64_t((events+1)/2)*c.length));
            ++events;
        };
        while(start<clock.frame(8*c.length)+1){
            player.begin({start,true,false,137},rate,false,send);
            player.until(23,send);player.until(257,send);
            start+=257;
        }
        assert(events==17);
        auto release=[&](unsigned,unsigned v,unsigned offset){assert(!v&&!offset);++events;};
        player.publish(Clip{});
        player.begin({start,true,false,137},rate,false,release);
        player.until(257,release);assert(events==18);
    }
    // Live input splits a callback. Publishing between drains cannot change
    // this block or release a held note until the next boundary.
    {
        ClipPlayer lane;
        lane.publish(c);
        unsigned hits=0;
        auto hit=[&](unsigned key,unsigned velocity,unsigned offset){
            assert(!key&&!offset&&velocity==(hits==0?1:0));++hits;
        };
        lane.begin({0,true,false,120},48000,false,hit);
        lane.until(0,hit);assert(!hits);
        lane.publish(Clip{});
        lane.until(1,hit);lane.until(128,hit);
        assert(hits==1&&lane.triggers.load()==1);
        lane.begin({128,true,false,120},48000,false,hit);
        lane.until(128,hit);
        assert(hits==2&&lane.triggers.load()==1);
    }
    ClipPlayer player;
    unsigned count=0;
    auto emit=[&](unsigned,unsigned,unsigned){++count;};
    c.loop=false;player.publish(c);
    player.begin({0,true,true,120},48000,false,emit);player.until(96000,emit);
    assert(count==1);
    player.begin({96000,true,false,120},48000,false,emit);player.until(96001,emit);
    assert(count==2);
    player.begin({0,true,true,120},48000,false,emit);player.until(1,emit);
    player.begin({1,false,false,120},48000,false,emit);assert(count==4);
    Sampler s;
    float pcm[128]{},l[16]{},r[16]{};
    s.midi(144,48,1,0);s.sequence(48,1,1);s.sequence(48,0,4);
    s.render(pcm,64,l,r,16,2);assert(s.activeVoices==1&&s.triggerCount==2);
    std::thread writer([&]{for(int i=0;i<20000;++i)player.publish(i%2?c:Clip{});});
    for(int i=0;i<20000;++i){
        player.begin({0,true,true,120},48000,false,emit);player.until(1,emit);
    }
    writer.join();
    puts("PASS: clip boundaries, pause, replacement, concurrency and sampler ownership");
}
