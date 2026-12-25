#include "../Sources/Relay/Waveform.h"
#include <cassert>
#include <cstdio>
#include <random>

int main(){
 std::mt19937 rng(42);
 Waveform wave;
 WaveView v{0,10000};auto z=v.zoom(.25,.1,10000);
 assert(z.start==2250&&z.count==1000&&z.frame(.25)==v.frame(.25));
 assert(z.fraction(z.frame(.75))==.75&&z.zoom(1,100,10000).start==0);
 assert(v.zoom(1,0,10000).start==9984);
 for(unsigned n:{1,63,64,65,511,512,4097,32769}){
  std::vector<float> pcm(2*n);
  for(unsigned i=0;i<n;i++){
   pcm[2*i]=float(rng()%1000)/1000;
   pcm[2*i+1]=-float(rng()%1000)/1000;
  }
  pcm[2*n-2]=1.3f;
  wave.build(pcm);
  Waveform unindexed;
  for(size_t a:{0u,1u,63u,64u,65u,511u,512u,n,n+1}){
   for(size_t len:{0,1,63,64,65,127,128,512}){
    auto actual=wave.query(pcm,a,a+len);
    auto direct=unindexed.query(pcm,a,a+len);
    for(int c=0;c<2;c++){
     Waveform::Range reference;
     for(size_t i=a;i<std::min<size_t>(n,a+len);++i)reference.add(pcm[2*i+c]);
     assert(actual[c].low==reference.low&&actual[c].high==reference.high);
     assert(direct[c].low==reference.low&&direct[c].high==reference.high);
    }
   }
  }
  for(unsigned k=0;k<500;k++){
   size_t a=k?rng()%n:0,b=k?a+1+rng()%(n-a):n;
   auto p=wave.query(pcm,a,b);
   for(int c=0;c<2;c++){
    Waveform::Range reference;
    for(size_t i=a;i<b;i++)reference.add(pcm[i*2+c]);
    assert(p[c].low==reference.low&&p[c].high==reference.high);
   }
  }
 }
 puts("PASS: exact stereo extrema, unaligned cuts, partial blocks, polarity, rebuild");
}
