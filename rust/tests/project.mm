// Test-only local pipe for prepared sampler data and the native reference mix.
// No file output, AU loading, host session or audio device.
#define main hostEntry
#include "../../Sources/Relay/main.mm"
#undef main
#include <cstdio>

template<typename T> static void writeValues(const T *values, size_t count) {
    require(fwrite(values, sizeof(T), count, stdout)==count, @"Pipe failed");
}
static void word(uint32_t value) { writeValues(&value,1); }
static void scalar(float value) { writeValues(&value,1); }

int main() { @autoreleasepool {
    struct stat info{};
    if (fstat(fileno(stdout), &info) || !S_ISFIFO(info.st_mode)) return 1;
    @try {
        NSString *path=NSProcessInfo.processInfo.environment[@"RELAY_TEST_PROJECT"];
        require(path.length,@"Set RELAY_TEST_PROJECT to a trusted local sampler project");
        auto doc=[NSDictionary dictionaryWithContentsOfFile:path];
        auto project=[RelayProject read:doc];
        require(project && project.tracks.count,@"Empty or invalid project");
        for (NSDictionary *t in project.tracks)
            require([t[@"kind"] isEqual:@"sample"],@"Only sampler tracks are supported");
        rate=44100;
        auto samples=loadSamples(project.tracks,rate);
        engine.replaceProject(project,&samples);
        word(unsigned(rate));
        word(project.bpm);
        word(unsigned(project.tracks.count));
        unsigned longest=0;
        for(unsigned i=0;i<engine.voices.size();++i) {
            auto &v=*engine.voices[i];
            auto &map=v.slices;
            word(v.length());
            longest=std::max(longest,v.length());
            writeValues(v.sample.pcm.data(),v.sample.pcm.size());
            word(map.root);word(map.count);
            writeValues(map.edge.data(),map.count+1);
            scalar(v.mix.gain);scalar(v.mix.pan);
            word(v.mix.mute);word(v.mix.solo);word(v.playing);word(v.sampler->choke);
            NSDictionary *clip=project.tracks[i][@"clip"] ?: emptyClip();
            word([clip[@"bars"] unsignedIntValue]);word([clip[@"loop"] boolValue]);word([clip[@"enabled"] boolValue]);
            NSArray *notes=clip[@"notes"];
            word(unsigned(notes.count));
            for(NSDictionary *note in notes)
                for(NSString *key in @[@"tick",@"duration",@"key",@"velocity"])
                    word([note[key] unsignedIntValue]);
        }
        engine.transport.play();
        constexpr unsigned n=512;
        const unsigned blocks=longest/n+2;
        word(blocks);word(n);
        float left[n],right[n];
        struct { UInt32 count; AudioBuffer channels[2]; } io={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
        for(unsigned i=0;i<blocks;++i) {
            require(!engine.mixTracks(nullptr,nullptr,n,reinterpret_cast<AudioBufferList*>(&io)),@"Render failed");
            scalar(engine.masterPeak);
            writeValues(left,n);writeValues(right,n);
        }
        engine.shutdown();
    } @catch(NSException *e) {
        fprintf(stderr, "%s\n",e.reason.UTF8String);
        return 2;
    }
}}
