// Optional local-file acceptance test. Never opens an audio device or writes PCM.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
int main(int argc,char **argv){@autoreleasepool{
 if(argc!=2)return 2;
 desktop=true;
 rate=44100;
 engine.project=[RelayProject new];
 engine.addTrack(@(argv[1]),@"sample");
 auto *track=engine.current();
 SliceMap map;
 assert(map.divide(16)&&engine.setSampler(0,&map,nil));
 auto dest=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 engine.saveProject(dest);
 engine.replaceProject([RelayProject read:[NSDictionary dictionaryWithContentsOfFile:dest]]);
 [NSFileManager.defaultManager removeItemAtPath:dest error:nil];
 track=engine.current();
 assert(track->slices.count==16&&track->slices.root==48);
 float left[256],right[256];
 struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
 auto renderBlock=[&]{assert(!mixTracks(nullptr,nullptr,256,(AudioBufferList*)&buf));};
 renderBlock();
 for(unsigned i=0;i<map.count;i++){
  auto start=map.boundary(i,track->length()),end=map.boundary(i+1,track->length());
  input.receive(0x2090007f|((map.root+i)<<8),0,0);
  input.receive(0x20800000|((map.root+i)<<8),0,0);
  for(unsigned pos=start;pos<end;pos+=256){
   renderBlock();
   for(unsigned j=0;j<256;j++){
    for(unsigned c=0;c<2;c++){
     auto index=pos+j;
     float expected=0;
     if(index<end){
      auto dist=std::min(index-start,end-index-1);
      auto ramp=std::min(44u,(end-start)/2);
      expected=track->sample.pcm[2*index+c]*std::min(1.f,(dist+1.f)/(ramp+1.f))*.6f;
     }
     assert(fabsf((c?right:left)[j]-std::clamp(expected,-1.f,1.f))<.00001f);
    }
   }
  }
  assert(!track->sampler->activeMask&&track->sampler->lastSlice==int(i));
 }
 assert(track->sampler->triggerCount==16&&!input.held&&!input.drops);
 printf("PASS: %u frames, 16 MIDI slices, exact stereo content and silence beyond each end after recall\n",track->length());
}}
