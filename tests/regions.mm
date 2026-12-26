// Offline only. No desktop, IPC, MIDI, plugins or output device.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>

// Absolute pass boundaries must survive both an exact and an interior split.
// A ramp makes source positions observable. Compare whole blocks with reads
// starting inside individual passes, including a seek near the hour limit.
static void repeatTiming(unsigned hz,unsigned device,RegionAsset *asset,unsigned offset=0){
 auto h=linearArrangement(hz);
 constexpr unsigned width=173;
 auto clip=@{@"id":@"a",@"source":@"ramp",@"startFrame":@0,@"lengthFrames":@(frameLimit(h)),
             @"repeatFrames":@(width),@"sourceOffsetFrames":@(offset)};
 auto media=@{@"ramp":asset};
 auto whole=compileRegions(@[clip],h,device,0,media);
 auto edge=[&](unsigned x){return regionFrame(x,hz,device);};
 for(unsigned pass:{2000u,frameLimit(h)/width-10}){
  unsigned boundary=pass*width;
  auto clips=[NSMutableArray arrayWithObject:clip];
  applyRegionEdit(clips,@{@"action":@"split",@"atFrame":@(boundary),@"region":@"a",@"id":@"b"},h,120,0);
  applyRegionEdit(clips,@{@"action":@"split",@"atFrame":@(boundary+79),@"region":@"b",@"id":@"c"},h,120,0);
  auto split=compileRegions(clips,h,device,0,media);
  unsigned from=edge(boundary)-43;
  for(int i=0;i<500&&!whole.prime(from,513);i++)usleep(1000);
  assert(whole.prime(from,513));
  float left[513],right[513],a[513],b[513];
  whole.read(nullptr,from,left,right,513);
  for(unsigned pos=0;pos<513;pos+=64)
   split.read(nullptr,from+pos,a+pos,b+pos,std::min(64u,513-pos));
  assert(!memcmp(left,a,sizeof a)&&!memcmp(right,b,sizeof b));
  float first[1],other[1];
  whole.read(nullptr,0,first,other,1);
  assert(first[0]!=0);
  for(unsigned i=0;i<3;++i){
   unsigned k=edge(boundary+i*width)-from;
   assert(left[k]==first[0]&&right[k]==other[0]&&left[k+1]!=left[k]);
  }
 }
}
static void pcmRepeatTiming(){
 auto asset=[RegionAsset new];
 for(int j=1;j<=256;j++){
  asset->sample.pcm.push_back(j);
  asset->sample.pcm.push_back(-j);
 }
 repeatTiming(44100,48000,asset);
 repeatTiming(48000,44100,asset);
 puts("PASS: PCM repeat timing, late seeks and bit-exact splits in both rate directions");
}

// Arbitrary seek into a streamed source, crossing both the PCM page edge
// and a short arrangement wrap. The render path never opens a file.
static void streamedRegionTest(){
 NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 constexpr unsigned hz=12000,total=32*hz,offset=8192*23-41;
 AudioWriter writer;
 assert(writer.start(path.fileSystemRepresentation,hz));
 float left[1024],right[1024];
 for(unsigned i=0;i<total;i+=1024){
  for(unsigned j=0;j<1024;j++){left[j]=float(i+j)/total;right[j]=-left[j];}
  assert(writer.push(left,right,1024));
  if(i%32768==0)usleep(12000);
 }
 assert(writer.finish());
 auto asset=decodeRegionSource(path,hz);
 assert(asset->sample.pcm.empty()&&asset->reader&&asset->direct);
 assert(asset->sample.frames()==total);
 auto row=@{@"id":@"stream",@"source":path,@"sourceOffsetFrames":@(offset),@"startFrame":@7,@"lengthFrames":@256};
 auto plan=compileRegions(@[row],@{@"sampleRate":@(hz),@"loopFrames":@270},hz,0,@{path:asset});
 // The wrap brings a distant trim into the window even though the current
 // block starts in silence. Check prefetch without using prime to queue it.
 TransportPlan transport{{265,true,false,120},0,270,true};
 plan.prefetchEdits(transport,8192);
 for(int i=0;i<500&&!asset->reader->ready(offset,256);i++)usleep(1000);
 assert(asset->reader->ready(offset,256));
 assert(plan.prime(0,540));
 plan.read(nullptr,0,left,right,540);
 assert(!asset->reader->misses()&&!asset->reader->failed());
 for(unsigned j=0;j<540;j++){
  auto t=j;
  float expected=t>=7&&t<263?float(offset+t-7)/total:0;
  assert(left[j]==expected&&right[j]==-expected);
 }
 repeatTiming(11025,hz,asset,offset);
 repeatTiming(13000,hz,asset,offset);
 assert(!asset->reader->misses()&&!asset->reader->failed());
 assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
 puts("PASS: stereo stream across page boundaries, trimmed offsets, silence and explicit transport wrap prefetch");
}

static void audioPlacementTests(){
 auto source=[](unsigned count,float first){
  auto asset=[RegionAsset new];
  for(unsigned j=0;j<count;++j){
   asset->sample.pcm.push_back(first+j);
   asset->sample.pcm.push_back(-first-j);
  }
  return asset;
 };
 for(unsigned i=0;i<2;++i){
  SampleData sample;
  sample.pcm.resize(1024);
  engine.addTrack(@"/tmp/source.wav",@"sample",&sample);
 }
 auto original=engine.project.document;
 NSString *a=engine.project.tracks[0][@"id"],*b=engine.project.tracks[1][@"id"];
 auto destinations=@[@{@"track":a,@"path":@"/first.wav"},@{@"track":b,@"path":@"/second.wav"}];
 auto assets=@{@"/first.wav":source(32,1),@"/second.wav":source(32,101)};
 auto reject=[&](NSArray *tracks,RegionSources *media,uint64_t start,uint64_t length,unsigned hz){
  auto revision=documentRevision;
  auto before=engine.project.document;
  @try{placeAudioTake(tracks,media,start,length,hz,0,0,nil);assert(false);}
  @catch(NSException *e){assert(documentRevision==revision&&[engine.project.document isEqual:before]);}
 };
 reject(destinations,@{@"/first.wav":assets[@"/first.wav"]},0,32,44100);
 reject(@[destinations[0],destinations[0]],assets,0,32,44100);
 reject(destinations,assets,0,31,44100);
 reject(destinations,assets,0,32,48000);
 reject(destinations,assets,UINT64_MAX,32,44100);
 engine.setMix(1,@{@"loopEnabled":@YES});
 reject(destinations,assets,4,32,44100);
 engine.setMix(1,@{@"loopEnabled":NSNull.null});
 assert([engine.project.document isEqual:original]);
 placeAudioTake(destinations,assets,4,32,44100,0,0,@"test.capture");
 auto first=engine.project.document;
 assert([history.undo.lastObject.client isEqual:@"test.capture"]);
 assert(!engine.project.arrangement[@"loopFrames"]);
 assert(arrangementLength()==BeatClock::ppq);
 assert([[RelayProject read:first].document isEqual:first]);
 replayEdit(false);assert([engine.project.document isEqual:original]);
 assert(!engine.voices[0]->regions.active&&!engine.voices[1]->regions.active);
 replayEdit(true);assert([engine.project.document isEqual:first]);
 auto loop=@[@{@"track":a,@"path":@"/loop.wav"}];
 // Starts halfway into [10,20), completes two wraps and stops at 18.
 // Check both visible spans against the complete chronological source.
 auto recorded=source(23,300);
 placeAudioTake(loop,@{@"/loop.wav":recorded},15,23,44100,10,20,nil);
 auto layered=engine.project.document;
 NSArray *parts=engine.project.tracks[0][@"regions"];
 assert(parts.count==4&&[parts[0][@"id"] isEqual:first[@"tracks"][0][@"regions"][0][@"id"]]);
 assert([parts[1][@"sourceOffsetFrames"] unsignedIntValue]==15);
 assert([parts[2][@"sourceOffsetFrames"] unsignedIntValue]==13);
 assert([parts[3][@"sourceOffsetFrames"] unsignedIntValue]==16);
 assert(![parts[3][@"id"] isEqual:parts[0][@"id"]]);
 auto verify=[&]{
  for(unsigned i=0;i<2;++i){
   float l[50],r[50];
   engine.voices[i]->regions.read(nullptr,0,l,r,50);
   for(int j=0;j<50;++j){
    float expected=j>=4&&j<36?1+j-4+i*100:0;
    if(!i&&j>=10&&j<20)expected=300+(j<18?15+j-10:13+j-18);
    assert(l[j]==expected&&r[j]==-expected);
   }
  }
 };
 verify();
 replayEdit(false);assert([engine.project.document isEqual:first]);
 replayEdit(true);assert([engine.project.document isEqual:layered]);verify();
 assert(engine.voices[0]->regions.sources[@"/loop.wav"]==recorded);
 // Partial coverage on either side of the loop leaves the middle alone.
 auto spans=AudioPlacement::spans(18,5,44100,44100,10,20);
 assert(spans.size()==2&&spans[0].start==10&&spans[0].end==13&&spans[0].offset==2);
 assert(spans[1].start==18&&spans[1].end==20&&spans[1].offset==0);
 auto converted=AudioPlacement::spans(48000,12000,48000,44100,0,0);
 assert(converted.size()==1&&converted[0].start==44100&&converted[0].end==55125);
 // Extending one lane cannot change another lane's timing.
 auto previous=engine.project.document;
 placeAudioTake(loop,@{@"/loop.wav":recorded},50,23,44100,0,0,nil);
 assert(engine.voices[0]->regions.spans.back().end==73);
 assert([engine.project.tracks[1] isEqual:previous[@"tracks"][1]]);
 replayEdit(false);
 assert([engine.project.document isEqual:previous]);
 history.reset();engine.shutdown();
 puts("PASS: multitrack audio placement, silent gaps, loop passes, split offsets, atomic rejection, undo and redo");
}

static void scheduleTests(){
 auto h=@{@"sampleRate":@44100,@"loopFrames":@11};
 auto rows=@[@{@"id":@"a",@"startFrame":@1,@"lengthFrames":@4,@"sourceOffsetFrames":@2},
             @{@"id":@"b",@"startFrame":@5,@"lengthFrames":@3,@"sourceOffsetFrames":@0}];
 auto plan=compileRegions(rows,h,44100,6);
 float pcm[]={1,-1,2,-2,3,-3,4,-4,5,-5,6,-6};
 float want[]={0,3,4,5,6,1,2,3,0,0,0};
 for(unsigned start:{0,1,3,5,8,10,11,100000}){
  float l[37],r[37];plan.read(pcm,start,l,r,37);
  for(unsigned j=0;j<37;j++)assert(l[j]==(start+j<11?want[start+j]:0)&&r[j]==-l[j]);
 }
 RegionSchedule mixed;
 @autoreleasepool{
  NSMutableDictionary *other=[rows[1] mutableCopy];other[@"source"]=@"/other";other[@"sourceOffsetFrames"]=@1;
  RegionAsset *asset=[RegionAsset new];asset->sample.pcm={0,0,9,-9,8,-8,7,-7};
  mixed=compileRegions(@[rows[0],other],h,44100,6,@{@"/other":asset});
  @try{compileRegions(@[other],h,44100,6);assert(false);}@catch(NSException *e){}
  other[@"lengthFrames"]=@4;
  @try{compileRegions(@[other],h,44100,6,mixed.sources);assert(false);}@catch(NSException *e){}
 }
 float left[11],right[11];
 mixed.read(pcm,3,left,right,11);
 float expected[]={5,6,9,8,7,0,0,0,0,0,0};
 for(int j=0;j<11;++j)assert(left[j]==expected[j]&&right[j]==-left[j]);
 // A 44.1 kHz source can decode one device frame short at 48 kHz.
 auto eof=compileRegions(@[rows[0]],h,48000,6);
 assert(eof.spans[0].source==2&&eof.spans[0].count==4);
 auto shortFile=compileRegions(@[@{@"id":@"x",@"startFrame":@0,@"lengthFrames":@6,@"sourceOffsetFrames":@0}],h,48000,6);
 shortFile.read(pcm,4,left,right,3);
 assert(left[0]==5&&left[1]==6&&left[2]==0);
 // The repeat window keeps its phase when split inside the third pass.
 NSMutableArray *clips=[NSMutableArray arrayWithObject:rows[0]];
 applyRegionEdit(clips,@{@"action":@"repeat",@"enabled":@YES,@"region":@"a",@"lengthFrames":@13},h,120,0);
 applyRegionEdit(clips,@{@"action":@"split",@"atFrame":@11,@"id":@"right",@"region":@"a"},h,120,0);
 assert([clips[1][@"phaseFrames"] intValue]==2);
 auto bounded=compileRegions(clips,h,44100,6);
 float a[20],b[20];bounded.read(pcm,0,a,b,20);
 for(int i=0;i<20;i++)assert(a[i]==(i>=1&&i<14?3+(i-1)%4:0)&&a[i]==-b[i]);
 applyRegionEdit(clips,@{@"action":@"trim",@"region":@"right",@"startFrame":@12},h,120,0);
 applyRegionEdit(clips,@{@"action":@"repeat",@"region":@"right",@"enabled":@NO},h,120,0);
 auto once=compileRegions(clips,h,44100,6);
 once.read(pcm,11,a,b,3);
 assert(a[0]==0&&a[1]==6&&a[2]==0);
 auto converted=compileRegions(rows,h,48000,7);
 assert(converted.spans[0].end==converted.spans[1].start);
 for(NSArray *bad in @[@[rows[0],rows[0]],@[rows[1],rows[0]],@[@{}]]){
  @try{compileRegions(bad,h,44100,6);assert(false);}@catch(NSException *e){}
 }
 @try{compileRegions(rows,h,44100,5);assert(false);}@catch(NSException *e){}
 puts("PASS: offsets, mid-region starts, gaps, adjacency, silence beyond end, rate conversion and bounds");
}

static void verify(NSDictionary *fixture,NSString *directory){
 unsigned loop=[fixture[@"loopFrames"] unsignedIntValue];
 assert(engine.voices.size()==13&&loop==1556471);
 unsigned total=0;
 std::vector<double> sum(loop*4);
 for(unsigned i=0;i<engine.voices.size();i++){
  auto &v=*engine.voices[i];
  NSDictionary *t=fixture[@"tracks"][i];
  assert(v.regions.active&&!v.playing&&v.length()==loop);
  std::vector<float> slices(2*loop);
  for(NSDictionary *r in t[@"regions"]){
   NSString *file=r[@"file"];
   assert([file isEqual:file.lastPathComponent]);
   auto part=decodeSample([directory stringByAppendingPathComponent:file],rate);
   size_t start=[r[@"startFrame"] unsignedIntValue];
   assert(part.pcm.size()==2*[r[@"lengthFrames"] unsignedIntValue]&&2*start+part.pcm.size()<=slices.size());
   std::copy(part.pcm.begin(),part.pcm.end(),slices.begin()+2*start);++total;
  }
  assert(!memcmp(slices.data(),v.sample.pcm.data(),slices.size()*sizeof(float)));
  for(unsigned j=0;j<loop*2;j++){
   float pan=[t[@"pan"] floatValue];
   float gain=[t[@"gain"] floatValue]*(1-std::max(0.f,j%2?-pan:pan));
   sum[j]+=double(slices[j])*gain;
  }
  float a[513],b[513];
  for(unsigned f=0;f<loop*2;){
   auto n=std::min(513u,loop*2-f);v.regions.read(v.sample.pcm.data(),f,a,b,n);
   for(unsigned j=0;j<n;j++){
    if(j+f>=loop){assert(a[j]==0&&b[j]==0);continue;}
    auto src=&slices[2*(j+f)];
    assert(!memcmp(a+j,src,4)&&!memcmp(b+j,src+1,4));
   }
   f+=n;
  }
 }
 assert(total==72);
 engine.transport.play();
 float l[512],r[512];
 struct {UInt32 count;AudioBuffer buffers[2];} io={2,{{1,sizeof(l),l},{1,sizeof(r),r}}};
 double peak=0,err=0;
 for(unsigned f=0;f<loop*2;){
  auto n=std::min(512u,loop*2-f);
  assert(!engine.mixTracks(nullptr,nullptr,n,(AudioBufferList*)&io));
  for(unsigned j=0;j<n;j++){
   auto src=&sum[2*(j+f)];
   peak=std::max({peak,std::abs(src[0]),std::abs(src[1])});
   err=std::max({err,std::abs(src[0]-l[j]),std::abs(src[1]-r[j])});
  }
  f+=n;
 }
 printf("13 bit-exact stereo stems, 72 sibling WAVs, %u frames, mix peak %.9g max error %.9g\n",loop*2,peak,err);
 assert(err<=2e-7); // Float accumulation versus an independent double sum.
 for(unsigned frame:{311294u,loop-73,loop+450001,0u}){
  assert(engine.transport.seek(frame));
  assert(!engine.mixTracks(nullptr,nullptr,512,(AudioBufferList*)&io));
  for(unsigned j=0;j<512;++j){
   auto src=&sum[2*(frame+j)];
   assert(std::abs(src[0]-l[j])<=2e-7&&std::abs(src[1]-r[j])<=2e-7);
  }
 }
 puts("PASS: mixed seek at drop, across seam, mid-region and back to zero");
}
int main(){@autoreleasepool{
 @try{
  rate=44100;engine.project=[RelayProject new];scheduleTests();pcmRepeatTiming();audioPlacementTests();streamedRegionTest();
  NSDictionary *env=NSProcessInfo.processInfo.environment;
  NSString *path=env[@"RELAY_REGIONS_FIXTURE"];
  if(path.length){
   NSData *data=[NSData dataWithContentsOfFile:path];
   auto project=importRegions(data);
   auto batch=loadSamples(project.tracks,rate);engine.replaceProject(project,&batch);
   NSData *bytes=engine.projectData();
   auto reopened=[RelayProject read:[NSPropertyListSerialization propertyListWithData:bytes options:0 format:nil error:nil]];
   assert(reopened&&[project.document isEqual:reopened.document]);
   auto samples=loadSamples(reopened.tracks,rate);engine.replaceProject(reopened,&samples);
   verify([NSJSONSerialization JSONObjectWithData:data options:0 error:nil],path.stringByDeletingLastPathComponent);
   NSDictionary *track=reopened.tracks.firstObject,*first=track[@"regions"][0];
   unsigned at=[first[@"startFrame"] unsignedIntValue]+[first[@"lengthFrames"] unsignedIntValue]/2;
   auto split=@{@"action":@"split",@"track":track[@"id"],@"region":first[@"id"],@"atFrame":@(at)};
   editRegions(@{@"op":@"regions-edit",@"edits":@[split]});
   assert(engine.voices[0]->regions.spans[1].start==at);
   replayEdit(false,@"regions");
   assert([engine.project.document isEqual:reopened.document]&&engine.transport.running());
   rate=48000;
   auto converted=loadSamples(reopened.tracks,rate);
   engine.replaceProject(reopened,&converted);
   for(unsigned i=0;i<13;i++){
    auto &v=*engine.voices[i];
    assert(v.regions.active);
    for(auto span:v.regions.spans)assert(span.source+span.end-span.start<=v.length());
   }
   puts("PASS: real project reload and all source bounds at 48 kHz");
   NSString *out=env[@"RELAY_REGIONS_EXPORT"];
   if(out.length){
    require([bytes writeToFile:out options:NSDataWritingWithoutOverwriting error:nil],@"Cannot create new project");
    PreparedProject saved;rate=44100;saved.read(out,rate);
    assert([saved.project.document isEqual:reopened.document]);
    engine.replaceProject(saved.project,&saved.samples);
    verify([NSJSONSerialization JSONObjectWithData:data options:0 error:nil],path.stringByDeletingLastPathComponent);
   }
  }
  engine.shutdown();
 }@catch(NSException *e){fprintf(stderr,"%s\n",e.reason.UTF8String);return 1;}
}}
