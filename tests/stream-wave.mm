#import <Cocoa/Cocoa.h>
#include "../Sources/Relay/StreamWaveform.h"
#include <cassert>
#include <cstdio>

// Isolate drawing from the audio backend and the host.
struct SampleData {
 std::vector<float> pcm;
 Waveform waveform;
 std::shared_ptr<StreamWaveform> streamWave;
 unsigned length=0;
 unsigned frames()const{return length;}
};
#include "../Sources/Relay/StereoPath.mm"

static void waitFor(const StreamWaveform &wave,uint64_t previous){
 for(unsigned i=0;i<1000&&wave.detailRevision()==previous;i++)usleep(1000);
 assert(wave.detailRevision()>previous);
 assert(StreamWaveform::revision()>=wave.detailRevision());
}

int main(){@autoreleasepool{
 SampleData source;
 constexpr unsigned count=3*60*48000+1;
 source.length=count;
 source.pcm.resize(size_t(count)*2);
 source.pcm[0]=-.75f;
 source.pcm[2*257]=.8f;
 source.pcm[2*258+1]=-.5f;
 source.pcm[2*16384]=.4f;
 source.pcm[2*(count-1)+1]=.7f;
 FILE *f=tmpfile();
 assert(f);
 assert(fwrite("test",1,4,f)==4);
 assert(fwrite(source.pcm.data(),sizeof(float)*2,count,f)==count);
 assert(fflush(f)==0);
 source.streamWave=std::make_shared<StreamWaveform>();
 auto &wave=*source.streamWave;
 assert(wave.build(fileno(f),4,count));
 StreamWaveform bad;
 assert(!bad.build(fileno(f),4,count+1));
 fclose(f);
 std::vector<float>().swap(source.pcm); // Streamed sources have no resident PCM.
 assert(wave.storageBytes()<2*1024*1024);
 auto peak=wave.query(0,count);
 assert(peak[0].low==-.75f&&peak[0].high==.8f);
 assert(peak[1].low==-.5f&&peak[1].high==.7f);
 auto last=wave.query(count-1,count);
 assert(last[1].high==.7f&&last[0].high==0);
 auto zoom=NSMakeRect(0,0,24,80);
 auto before=stereoPath(source,{258,10},zoom,1);
 assert(!before->columns.empty());
 waitFor(wave,0);
 auto after=stereoPath(source,{258,10},zoom,1);
 assert(after->samples.size()==22);
 assert(after->samples[0].y==20);
 assert(after->samples[11].y>60);
 auto old=wave.detailRevision();
 auto columns=stereoPath(source,{1,50001},NSMakeRect(0,0,127,80),1);
 assert(columns->columns.size()==254);
 waitFor(wave,old);
 auto detail=wave.detail({1,50001},127);
 assert(detail&&detail->peaks.front()[0].low==0&&detail->peaks.front()[0].high==.8f);
 assert(detail->peaks.front()[1].low==-.5f);
 assert(detail->peaks[41][0].high==.4f);
 assert(!wave.detail({0,count},128));
 assert(!wave.detail({count,10},8));
 // Replace pending projections during a long pan. The last request must
 // settle even when earlier windows exceed the detail cache budget.
 for(unsigned i=0;i<500;i++)wave.detail({i*4800,2000},1000);
 WaveView final{count-100,100};
 auto exact=wave.detail(final,100);
 for(unsigned i=0;i<2000&&!exact;i++){
  usleep(1000);
  exact=wave.detail(final,100);
 }
 assert(exact&&exact->peaks.back()[1].high==.7f);
 assert(wave.storageBytes()<2*1024*1024);
 printf("PASS: streamed waveform overview, asynchronous sample zoom, independent stereo peaks, EOF and cut isolation (%zu bytes)\n",wave.storageBytes());
}}
