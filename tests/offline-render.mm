#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>

static bool rejects(NSString *path,int64_t start,int64_t end){
 @try{offlineRender(path,start,end);}
 @catch(NSException *){return true;}
 return false;
}

int main(){@autoreleasepool{
 NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 auto fs=NSFileManager.defaultManager;
 assert([fs createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]);
 @try{
  engine.project=[RelayProject new];
  engine.setBpm(137);
  // A two-bar source can repeat into a partial final pass. A later disabled
  // placement and spare capacity on the lane must not lengthen the song.
  auto lane=@{@"enabled":@YES,@"bars":@64,@"placements":@[
   @{@"enabled":@YES,@"startTick":@960,@"bars":@2,@"durationTicks":@8280},
   @{@"enabled":@NO,@"startTick":@12000,@"bars":@2}]};
  assert(midiEndTick(lane)==9240);
  assert(midiEndTick(@{@"enabled":@NO,@"bars":@4,@"notes":@[@{}]})==0);
  assert(songEnd().frame==0&&arrangementLength()==Timeline::span);
  SampleData sample;
  for(int i=0;i<173;i++){
   sample.pcm.push_back(i/256.f);
   sample.pcm.push_back(-i/256.f);
  }
  engine.addTrack(@"/unused.wav",@"sample",&sample);
  engine.setMix(0,@{@"loopEnabled":@YES,@"gain":@1});
  assert(songEnd().frame==173);
  assert(engine.transport.seek(4567));
  NSString *all=[dir stringByAppendingPathComponent:@"all.wav"];
  NSString *part=[dir stringByAppendingPathComponent:@"part.wav"];
  assert(rejects(all,-1,10)&&rejects(all,1,1)&&rejects(all,0,INT64_MAX));
  assert(![fs fileExistsAtPath:all]);
  auto metadata=offlineRender(all,0,947);
  assert([metadata[@"peak"] floatValue]>0);
  assert(rejects(all,0,100));
  offlineRender(part,313,947);
  auto full=decodeSample(all,rate),slice=decodeSample(part,rate);
  BeatClock clock{rate,137};
  assert(full.frames()==clock.frame(947));
  assert(slice.frames()==clock.frame(947)-clock.frame(313));
  assert(std::equal(slice.pcm.begin(),slice.pcm.end(),full.pcm.begin()+clock.frame(313)*2));
  assert(!engine.transport.running()&&engine.transport.position()==4567);
  assert(engine.voices[0]->position.load()==0);
  assert([fs contentsOfDirectoryAtPath:dir error:nil].count==2);
  auto end=songEnd();
  NSString *autoPath=[dir stringByAppendingPathComponent:@"song.wav"];
  auto song=offlineRender(autoPath,0,end.tick,end.frame);
  assert([song[@"frames"] unsignedIntValue]==173&&decodeSample(autoPath,rate).frames()==173);
  // Reimport a streamed source. Start far inside it so the renderer
  // needs disk pages beyond the startup cache, then verify every frame.
  NSString *longPath=[dir stringByAppendingPathComponent:@"long.wav"];
  engine.setMix(0,@{@"loopEnabled":@NO});
  auto repeat=@{@"id":@"short",@"startFrame":@0,@"lengthFrames":@(unsigned(rate*40)),
                @"sourceOffsetFrames":@0,@"repeatFrames":@173};
  engine.project.arrangement=linearArrangement(rate);
  engine.updateTrack(0,@{@"regions":@[repeat]});
  engine.voices[0]->regions=compileRegions(@[repeat],engine.project.arrangement,rate,173);
  offlineRender(longPath,0,BeatClock::bar*20);
  auto *source=decodeRegionSource(longPath,rate);
  assert(source->reader);
  auto header=linearArrangement(rate);
  auto region=@{@"id":@"a",@"startFrame":@0,@"lengthFrames":@(full.frames()),
                @"sourceOffsetFrames":@(unsigned(rate*31)),@"source":longPath};
  engine.project.arrangement=header;
  engine.setMix(0,@{@"loopEnabled":@NO});
  engine.updateTrack(0,@{@"regions":@[region]});
  engine.voices[0]->regions=compileRegions(@[region],header,rate,173,@{longPath:source});
  assert(songEnd().frame==full.frames()&&songEnd().tick==947);
  NSString *stream=[dir stringByAppendingPathComponent:@"stream.wav"];
  offlineRender(stream,0,947);
  auto rendered=decodeSample(stream,rate);
  assert(rendered.frames()==full.frames());
  for(unsigned i=0;i<rendered.frames();i++){
   auto offset=(i+unsigned(rate*31))%173;
   assert(rendered.pcm[2*i]==full.pcm[2*offset]&&rendered.pcm[2*i+1]==full.pcm[2*offset+1]);
  }
  assert(!source->reader->misses());
  for(NSDictionary *row in effectCatalog()){
   if([row[@"subtype"] unsignedIntValue]!=kAudioUnitSubType_Delay||
      [row[@"manufacturer"] unsignedIntValue]!=kAudioUnitManufacturer_Apple)continue;
   NSMutableDictionary *fx=[row mutableCopy];
   fx[@"id"]=NSUUID.UUID.UUIDString;
   fx[@"bypass"]=@NO;
   auto &voice=*engine.voices[0];
   voice.rack.load(@[fx],rate,voice.chain);
   engine.updateTrack(0,@{@"inserts":@[fx]});
   auto delayed=offlineRender([dir stringByAppendingPathComponent:@"delay.wav"],0,3840);
   assert([delayed[@"peak"] doubleValue]>0);
   puts("Offline AU insert passed");
   break;
  }
  engine.shutdown();
 }@finally{[fs removeItemAtPath:dir error:nil];}
 puts("Offline WAV range, isolation and overwrite safety passed");
 return 0;
}}
