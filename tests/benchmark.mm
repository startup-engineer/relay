// Offline only. No output device, keyboard, session files or recorded material.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
#include <chrono>
#include <thread>

namespace {
constexpr unsigned trials=3000;
using Clock=std::chrono::steady_clock;

void measure(const char *name,unsigned n,unsigned voices=0,bool midi=false,bool overdub=false,bool paced=false){
    float left[256],right[256];
    struct {UInt32 count; AudioBuffer channels[2];} buffer={
        2,{{1,n*4,left},{1,n*4,right}}
    };
    AudioTimeStamp ts{};
    ts.mFlags=kAudioTimeStampSampleTimeValid;
    std::vector<double> times(trials);
    engine.transport.stop();
    engine.transport.play();
    for(unsigned block=0;block<trials+100;++block){
        if(voices && block%(40000/n)==0){
            for(unsigned i=0;i<engine.voices.size();++i){
                auto *track=engine.voices[i];
                track->sampler->stop();
                for(unsigned v=0;v<voices;++v)track->sampler->midi(144,48,1,0);
            }
        }
        if(midi&&(!overdub||block%32==0)){
            auto token=input.sourceToken(0);
            // Outside the playable key range. Exercise live routing and tape
            // writes separately from the voice rendering in the full workload.
            for(unsigned key=0;key<(overdub?1:8);key++){
                input.receive(0x20900040|(key<<8),0,token);
                input.receive(0x20800000|(key<<8),0,token);
            }
        }
        ts.mSampleTime=frames.load();
        auto start=Clock::now();
        OSStatus error=render(nullptr,nullptr,&ts,0,n,(AudioBufferList*)&buffer);
        double us=std::chrono::duration<double,std::micro>(Clock::now()-start).count();
        assert(!error);
        if(paced)usleep(500); // Excluded from callback timing. Let the reader refill.
        if(block>=100)times[block-100]=us;
        for(unsigned i=0;i<engine.voices.size();++i){
            auto &track=*engine.voices[i];
            assert(!track.error);
            if(track.sampler)assert(track.sampler->activeVoices==voices);
        }
    }
    std::sort(times.begin(),times.end());
    double budget=n*1e6/rate;
    printf("%s,%u,%.2f,%.2f,%.2f,%.2f,%td\n",name,n,times[trials/2],
           times[trials*99/100],times.back(),budget,
           times.end()-std::upper_bound(times.begin(),times.end(),budget));
}

// Use the same dense sampler workload with and without the master tap.
// Writer setup, finalization and file removal are outside the timed callback.
void resample(unsigned n){
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    AudioPass pass;
    assert(pass.startStream(AudioFeed::Master,path.fileSystemRepresentation,unsigned(rate)));
    engine.audioPass=&pass;
    measure("resample32",n,16);
    engine.audioPass=nullptr;
    assert(!pass.failed&&pass.length==uint64_t(trials+100)*n);
    pass.cancel();
}

// Deliberately short repeats exercise both the direct and converted clocks.
void repeats(){
    rate=48000;
    for(unsigned i=0;i<32;i++){
        auto track=std::make_unique<Track>(engine.nextID++);
        track->sampler=std::make_unique<Sampler>();
        track->audioLane=true;
        track->sample.pcm.resize(512,.001f);
        engine.voices.append(std::move(track));
    }
    auto row=@{@"id":@"loop",@"sourceOffsetFrames":@0,@"startFrame":@0,
               @"repeatFrames":@17,@"lengthFrames":@1000000};
    for(unsigned hz:{48000u,44100u}){
        for(unsigned i=0;i<32;i++)
            engine.voices[i]->regions=compileRegions(@[row],linearArrangement(hz),rate,256);
        for(unsigned n:{64u,128u,256u})measure(hz==rate?"repeat32":"converted32",n);
    }
}

// Exercise independent reader caches on the same backing file. This
// measures callback cost and refill scheduling, not cold SSD throughput.
void streaming(){
    rate=48000;
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    AudioWriter writer;
    assert(writer.start(path.fileSystemRepresentation,48000));
    constexpr unsigned total=32*48000;
    float pcm[1024]={.001f};
    for(unsigned i=0;i<total;i+=1024){
        assert(writer.push(pcm,pcm,1024));
        if(i%32768==0)usleep(8000);
    }
    assert(writer.finish());
    auto row=@{@"id":@"stream",@"source":path,@"sourceOffsetFrames":@0,@"startFrame":@0,@"lengthFrames":@(total)};
    for(unsigned i=0;i<32;i++){
        auto track=std::make_unique<Track>(engine.nextID++);
        track->sampler=std::make_unique<Sampler>();
        track->audioLane=true;
        auto asset=decodeRegionSource(path,rate);
        assert(asset->reader&&asset->sample.pcm.empty());
        track->regions=compileRegions(@[row],linearArrangement(48000),48000,0,@{path:asset});
        engine.voices.append(std::move(track));
    }
    assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
    measure("stream32",128,0,false,false,true);
    assert(engine.transport.position()>=trials*128);
    for(unsigned i=0;i<32;i++){
        auto asset=engine.voices[i]->regions.sources[path];
        assert(!asset->reader->failed()&&!asset->reader->misses());
    }
}

// Saturate lane density with 32 independent assets per lane, repeated
// across 4096 spans. Time the command on the control thread while rendering.
void resourceQueries(){
    rate=48000;
    constexpr unsigned lanes=32,assets=32,regions=4096,frames=128;
    for(unsigned i=0;i<lanes;++i){
        auto track=std::make_unique<Track>(engine.nextID++);
        track->sampler=std::make_unique<Sampler>();
        track->audioLane=true;
        auto &plan=track->regions;
        plan.active=true;
        NSMutableDictionary *sources=[NSMutableDictionary dictionary];
        for(unsigned j=0;j<regions;++j){
            NSString *key=[@(j%assets) stringValue];
            if(j<assets){
                RegionAsset *asset=[RegionAsset new];
                asset->sample.pcm.resize(2*frames);
                sources[key]=asset;
            }
            RegionAsset *source=sources[key];
            plan.spans.push_back({j*frames,(j+1)*frames,0,frames,&source->sample});
        }
        plan.sources=[sources copy];
        engine.voices.append(std::move(track));
    }
    std::atomic<bool> done=false;
    std::thread audio([&]{
        measure("resource32",frames,0,false,false,true);
        done=true;
    });
    std::vector<double> queries;
    while(!done){
        @autoreleasepool{
            auto start=Clock::now();
            NSDictionary *result=dispatchDesktop(@{@"op":@"resources"},nil);
            assert([result[@"live"][@"assets"] unsignedIntValue]==lanes*assets);
            queries.push_back(std::chrono::duration<double,std::micro>(Clock::now()-start).count());
        }
        usleep(10000);
    }
    audio.join();
    assert(queries.size()>1);
    std::sort(queries.begin(),queries.end());
    constexpr double budget=1e6/60;
    fprintf(stderr,"%zu control queries, p99 %.2f us, max %.2f us, %td over 16.67 ms\n",
            queries.size(),queries[queries.size()*99/100],queries.back(),
            queries.end()-std::upper_bound(queries.begin(),queries.end(),budget));
}

void samples(bool recording,bool audio=false){
    for(unsigned i=0;i<32;++i){
        auto track=std::make_unique<Track>(engine.nextID++);
        track->sampler=std::make_unique<Sampler>();
        track->sample.pcm.resize(2*48000);
        engine.voices.append(std::move(track));
    }
    for(unsigned n:{64u,128u,256u}){
        for(unsigned i=0;i<engine.voices.size();i++){engine.voices[i]->playing=false;engine.voices[i]->sampler->stop();}
        if(audio){
            measure("full",n,16);
            resample(n);
            continue;
        }
        if(recording){
            for(unsigned i=0;i<32;i++)engine.voices[i]->armed=true;
            engine.publishArms();
            measure("monitor32",n,0,true);
            TakeCapture capture;
            assert(capture.tape.begin(rate,engine.transport.bpm(),0));
            engine.capture=&capture;
            measure("record32",n,0,true);
            engine.capture=nullptr;
            assert(!capture.failed&&capture.strikes==8*(trials+100)&&!input.drops);
            assert(capture.tape.finish(capture.endFrame));
            assert(capture.tape.count()==8*(trials+100));
            TakeCapture loop;
            auto bpm=engine.transport.bpm();
            auto period=BeatClock{rate,double(bpm)}.frame(3840);
            assert(loop.tape.begin(rate,bpm,0)&&loop.tape.setLoop(0,3840));
            assert(loop.prepareReplay(period)&&engine.transport.setLoop(0,period));
            engine.capture=&loop;
            measure("overdub32",n,0,true,true);
            engine.capture=nullptr;
            engine.transport.clearLoop();
            assert(!loop.failed&&!loop.replay.overloaded()&&!input.drops);
            assert(loop.pass>1&&loop.strikes==(trials+99)/32+1);
            continue;
        }
        measure("idle",n);
        for(unsigned i=0;i<engine.voices.size();i++)engine.voices[i]->playing=true;
        assert(engine.transport.setLoop(0,48000));
        measure("loops",n);
        engine.transport.clearLoop();
        for(unsigned i=0;i<engine.voices.size();i++)engine.voices[i]->playing=false;
        measure("mono",n,1);
        measure("four",n,4);
        measure("full",n,16);
        // Exercise scheduling on all tracks without hitting a mapped sampler key.
        Clip dense;
        for(unsigned j=0;j<Clip::limit;++j)assert(dense.add(j*15,1,0,1));
        assert(dense.compile());
        for(unsigned i=0;i<engine.voices.size();i++){engine.voices[i]->sampler->stop();engine.voices[i]->player.publish(dense);}
        auto before=engine.voices[0]->player.triggers.load();
        measure("sequencer",n);
        assert(engine.voices[0]->player.triggers.load()>before);
        for(unsigned i=0;i<engine.voices.size();i++)engine.voices[i]->player.publish(Clip{});
    }
}
}

int main(int argc,char **argv){@autoreleasepool{
    desktop=true;
    engine.project=[RelayProject new];
    ring.configure(48000*30);
    puts("workload,frames,median_us,p99_us,max_us,budget_us,misses");
    if(argc==1)samples(false);
    else if(argc==2&&!strcmp(argv[1],"--repeats"))repeats();
    else if(argc==2&&!strcmp(argv[1],"--resources"))resourceQueries();
    else if(argc==2&&!strcmp(argv[1],"--streaming"))streaming();
    else if(argc==2&&!strcmp(argv[1],"--audio-recording"))samples(false,true);
    else if(argc==2&&!strcmp(argv[1],"--recording"))samples(true);
    else @try{
        for(int i=1;i<argc;++i)engine.addTrack(@(argv[i]),@"instrument");
        for(unsigned n:{64u,128u,256u})measure("idle-AUs",n);
        engine.replaceProject([RelayProject new]); // Dispose AUs before plugin globals exit.
    }@catch(NSException *e){
        fprintf(stderr,"%s\n",e.reason.UTF8String);
        return 1;
    }
}}
