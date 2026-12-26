// Standalone local quality bench. No host, hardware, plug-ins or session.
#include <rubberband/RubberBandStretcher.h>
#include <signalsmith-stretch.h>
#include <sndfile.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <vector>
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>

static void require(bool ok,NSString *why){
 if(!ok)[NSException raise:@"Comparison" format:@"%@",why];
}
static void check(OSStatus status,NSString *step){require(!status,step);}
#include "../Sources/Relay/ClipDocument.h"
#include "../Sources/Relay/SampleData.h"
#include "../Sources/Relay/Regions.h"

namespace {
constexpr unsigned hz=48000;
using PCM=std::vector<float>;
using Planes=std::array<PCM,2>;
using Band=RubberBand::RubberBandStretcher;

void rubber(Planes &in,Planes &out){
 unsigned n=in[0].size(),m=out[0].size();
 Band engine(hz,2,Band::OptionProcessOffline|Band::OptionEngineFiner|
             Band::OptionChannelsTogether|Band::OptionThreadingNever,double(m)/n);
 require(engine.getEngineVersion()==3,@"Rubber Band R3 required");
 constexpr unsigned block=4096;
 engine.setExpectedInputDuration(n);
 engine.setMaxProcessSize(block);
 unsigned written=0;
 for(bool study:{true,false}){
  for(unsigned pos=0;pos<n;pos+=block){
   unsigned count=std::min(n-pos,block);
   const float *src[]={in[0].data()+pos,in[1].data()+pos};
   if(study){engine.study(src,count,pos+count==n);continue;}
   engine.process(src,count,pos+count==n);
   while(engine.available()>0){
    auto ready=unsigned(engine.available());
    require(ready<=m-written,@"R3 produced extra frames");
    float *dst[]={out[0].data()+written,out[1].data()+written};
    require(engine.retrieve(dst,ready)==ready,@"Incomplete R3 read");
    written+=ready;
   }
  }
 }
 require(written==m,@"Short R3 output");
}

void reference(unsigned engine,SampleData &sample,unsigned frames){
 unsigned n=sample.frames();
 Planes in{PCM(n),PCM(n)},out{PCM(frames),PCM(frames)};
 for(unsigned i=0;i<n;++i)for(unsigned c=0;c<2;++c)in[c][i]=sample.pcm[2*i+c];
 if(engine==1)rubber(in,out);
 else{
  signalsmith::stretch::SignalsmithStretch<float> stretch(42);
  stretch.presetDefault(2,hz);
  require(stretch.exact(in,n,out,frames),@"Source too short for Signalsmith");
 }
 sample.pcm.resize(2*frames);
 for(unsigned i=0;i<frames;++i)for(unsigned c=0;c<2;++c)sample.pcm[2*i+c]=out[c][i];
 sample.waveform.build(sample.pcm);
}

void save(NSString *path,const PCM &pcm){
 SF_INFO info{};
 info.samplerate=hz;info.channels=2;info.format=SF_FORMAT_WAV|SF_FORMAT_FLOAT;
 require(![NSFileManager.defaultManager fileExistsAtPath:path],@"Use an empty output directory");
 auto file=sf_open(path.fileSystemRepresentation,SFM_WRITE,&info);
 require(file,@"Could not create listening WAV");
 size_t count=sf_write_float(file,pcm.data(),pcm.size());
 require(!sf_close(file)&&count==pcm.size(),@"Incomplete WAV");
}

// Measure the complete offline job, including decode, layout conversions and
// output waveform construction. Timing excludes file export and diagnostics.
RegionAsset *render(unsigned which,NSString *path,NSDictionary *spec,unsigned bpm){
 if(!which)return Warp::prepare(path,spec,hz,bpm,hz);
 RegionAsset *asset=[RegionAsset new];
 asset->sample=decodeSample(path,hz);
 reference(which,asset->sample,[spec[@"renderFrames"] unsignedIntValue]);
 return asset;
}

double pitchHz(const PCM &pcm){
 double first=0,last=0;
 unsigned crossings=0;
 unsigned n=pcm.size()/2;
 for(unsigned i=n/4;i<3*n/4;i++){
  double a=pcm[2*i-2],b=pcm[2*i];
  if(a<=0&&b>0){
   last=i-b/(b-a);
   if(!crossings++)first=last;
  }
 }
 require(crossings>1,@"Missing pitch probe");
 return hz*(crossings-1)/(last-first);
}

void measure(FILE *report,NSString *name,unsigned bpm,NSString *engine,const PCM &audio,unsigned n){
 double peak=0,sum=0;
 for(float x:audio){
  peak=std::max(peak,std::abs(double(x)));
  sum+=double(x)*x;
 }
 require(sum>0,@"Silent render");
 fprintf(report,"%s,%u,%s,%.4f,%.4f,",name.UTF8String,bpm,engine.UTF8String,
         20*std::log10(peak),10*std::log10(sum/audio.size()));
 if([name isEqual:@"tone"]){
  double f=pitchHz(audio);
  fprintf(report,"%.5f,,\n",f);
  require(std::abs(f-440)<2,@"Check sustained pitch");
 }else if([name isEqual:@"impulse"]){
  // Peak timing and concentration on sixteen well-separated impulses.
  // A low timing error can still accompany a diffuse attack.
  unsigned m=audio.size()/2;
  double jitter=0,centered=0;
  for(unsigned i=0;i<16;++i){
   unsigned at=std::lround(double(std::lround((i+.5)*n/16))*m/n);
   unsigned maxAt=at;
   unsigned radius=std::min(hz/12,m/34);
   for(unsigned j=at-radius;j<=at+radius;j++)
    if(std::abs(audio[2*j])>std::abs(audio[2*maxAt]))maxAt=j;
   require(std::abs(audio[2*maxAt])>1e-4,@"Missing attack");
   jitter+=std::abs(double(maxAt)-at);
   for(unsigned j=maxAt-hz/500;j<=maxAt+hz/500;j++)
    for(unsigned c=0;c<2;c++)centered+=double(audio[2*j+c])*audio[2*j+c];
  }
  fprintf(report,",%.4f,%.3f\n",1000*jitter/(16*hz),100*centered/sum);
 }else fprintf(report,",,\n");
}

void compare(NSString *path,NSString *name,NSString *mode,unsigned beats,NSString *dir,FILE *report,bool probe=false,unsigned originalBpm=0){
 auto source=decodeSample(path,hz);
 unsigned n=source.frames();
 require(n>hz&&n<30*hz,@"Expected a short test loop");
 if(!probe)save([dir stringByAppendingPathComponent:[name stringByAppendingString:@"-original.wav"]],source.pcm);
 // A duration multiple changes the marker tick span while keeping the
 // project BPM integral, including for e.g. 134 BPM at quarter speed.
 std::vector<unsigned> targets=originalBpm?std::vector<unsigned>{50,200,400}:std::vector<unsigned>{120,145};
 unsigned originalTicks=beats*BeatClock::ppq;
 if(originalBpm){
  auto expected=BeatClock{hz,double(originalBpm)}.frame(originalTicks);
  require(std::abs(double(n)-expected)<=2,@"Expected exactly eight beats for the extreme fixture");
 }
 for(unsigned target:targets){
  unsigned bpm=originalBpm?:target;
  unsigned ticks=originalBpm?originalTicks*target/100:originalTicks;
  unsigned m=BeatClock{hz,double(bpm)}.frame(ticks);
  auto spec=@{@"id":NSUUID.UUID.UUIDString,@"sourceFrames":@(n),@"sourceOffsetFrames":@0,
              @"mode":mode,@"renderFrames":@(m),@"ticks":@(ticks),
              @"markers":@[@{@"sourceFrame":@0,@"tick":@0},@{@"sourceFrame":@(n),@"tick":@(ticks)}]};
  NSArray *engines=@[@"relay",@"rubberband",@"signalsmith"];
  std::array<std::vector<double>,3> times;
  for(unsigned pass=0;pass<=(probe?0:6);++pass)for(unsigned i=0;i<3;++i){@autoreleasepool{
   unsigned which=(i+pass)%3;
   auto start=std::chrono::steady_clock::now();
   auto asset=render(which,path,spec,bpm);
   double ms=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
   auto &pcm=asset->sample.pcm;
   require(pcm.size()==2*m&&std::all_of(pcm.begin(),pcm.end(),[](float x){return std::isfinite(x);}),@"Invalid render");
   if(pass)times[which].push_back(ms);
   else{
    auto key=[NSString stringWithFormat:@"%@-%u-%@.wav",name,target,engines[which]];
    measure(report,name,target,engines[which],pcm,n);
    if(!probe)save([dir stringByAppendingPathComponent:key],pcm);
   }
  }}
  if(probe)continue;
  for(unsigned e=0;e<3;++e){
   auto &v=times[e];
   std::sort(v.begin(),v.end());
   double median=(v[2]+v[3])/2;
   printf("%s,%u,%s,%u,%u,%.3f,%.3f,%.3f,%.1f\n",name.UTF8String,target,[engines[e] UTF8String],n,m,v.front(),median,v.back(),1000.*m/hz/median);
  }
  fflush(stdout);
 }
}
}

int main(int argc,char **argv){@autoreleasepool{
 bool extreme=argc==6&&!strcmp(argv[5],"--extreme");
 if(!extreme&&argc!=5){fprintf(stderr,"Usage: stretch-compare OUTPUT_DIR DRUMS CHORDS VOCAL or VOCAL CHORDS STRINGS --extreme\n");return 2;}
 FILE *report=fopen([@(argv[1]) stringByAppendingPathComponent:@"quality.csv"].fileSystemRepresentation,"wx");
 if(!report){perror("Create quality.csv in fresh destination");return 1;}
 @try{
  const char *axis=extreme?"duration_percent":"bpm";
  fprintf(report,"fixture,%s,engine,peak_dbfs,rms_dbfs,tone_hz,mean_abs_peak_error_ms,energy_within_2ms_of_peak_pct\n",axis);
  printf("fixture,%s,engine,in_frames,out_frames,min_ms,median_ms,max_ms,realtime_x\n",axis);
  if(extreme){
   compare(@(argv[2]),@"vocal",@"stretch",8,@(argv[1]),report,false,134);
   compare(@(argv[3]),@"chords",@"stretch",8,@(argv[1]),report,false,130);
   compare(@(argv[4]),@"strings",@"stretch",8,@(argv[1]),report,false,120);
  }else{
   compare(@(argv[2]),@"drums",@"beats",16,@(argv[1]),report);
   compare(@(argv[3]),@"chords",@"stretch",8,@(argv[1]),report);
   compare(@(argv[4]),@"vocal",@"stretch",32,@(argv[1]),report);
  }
  unsigned n=std::lround(8.*60*hz/134);
  for(NSString *name in @[@"tone",@"impulse"]){
   PCM probe(2*n);
   bool tone=[name isEqual:@"tone"];
   if(tone)for(unsigned i=0;i<n;i++)
    probe[2*i]=probe[2*i+1]=.5f*std::sin(2*M_PI*440*i/hz);
   else for(unsigned i=0;i<16;i++){
    unsigned at=std::lround((i+.5)*n/16);
    probe[2*at]=probe[2*at+1]=.8f;
   }
   auto path=[@(argv[1]) stringByAppendingPathComponent:[name stringByAppendingString:@"-probe.wav"]];
   save(path,probe);
   compare(path,name,tone?@"stretch":@"beats",8,@(argv[1]),report,true,extreme?134:0);
  }
  require(!fclose(report),@"Complete quality report");
 }@catch(NSException *e){fprintf(stderr,"%s\n",e.reason.UTF8String);return 1;}
}}
