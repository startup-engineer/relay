#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>

static NSDictionary *renderTicks(NSString *path,int64_t first,int64_t last){
 return offlineRender(path,renderRange(@{@"startTick":@(first),@"endTick":@(last)}));
}
static void checkLimits(){
 for(double bpm:{30.,120.,137.,300.}){
  BeatClock clock{48000,bpm};
  uint64_t hour=uint64_t(bpm)*60*BeatClock::ppq;
  Offline::Range exact(clock,0,{clock.frame(hour),hour});
  assert(!exact.failure()&&exact.maxEndTick()==hour);
  Offline::Range over(clock,0,{clock.frame(hour+1),hour+1});
  assert([over.failure() isEqual:@"render_horizon"]&&over.end>over.maxEnd);
 }
 BeatClock high{192000,137};
 uint64_t last=Offline::maxWavFrames;
 Offline::Range exact(high,0,{last,high.lower(last)});
 assert(!exact.failure()&&exact.maxEnd==last&&exact.wavLimited);
 assert(high.frame(exact.maxEndTick())<=last&&high.frame(exact.maxEndTick()+1)>last);
 Offline::Range over(high,0,{last+1,high.lower(last+1)});
 assert([over.failure() isEqual:@"wav_capacity"]);
 Offline::Range trimmed(high,1,{last+1,high.lower(last+1)});
 assert(!trimmed.failure()&&trimmed.maxEnd==last+high.frame(1));
}
static bool rejects(NSString *path,int64_t start,int64_t end){
 @try{renderTicks(path,start,end);}
 @catch(NSException *){return true;}
 return false;
}

int main(){@autoreleasepool{
 NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 auto fs=NSFileManager.defaultManager;
 assert([fs createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]);
 @try{
  checkLimits();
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
  auto metadata=renderTicks(all,0,947);
  assert([metadata[@"peak"] floatValue]>0);
  assert(rejects(all,0,100));
  renderTicks(part,313,947);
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
  auto song=offlineRender(autoPath,{renderClock(),0,end});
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
  renderTicks(longPath,0,BeatClock::bar*20);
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
  renderTicks(stream,0,947);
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
   auto delayed=renderTicks([dir stringByAppendingPathComponent:@"delay.wav"],0,3840);
   assert([delayed[@"peak"] doubleValue]>0);
   puts("Offline AU insert passed");
   break;
  }
  // A valid placement need not fit the export window. Tempo changes
  // eligibility without truncating the placement or changing its ticks.
  auto ticks=1801*BeatClock::bar;
  auto partDoc=@{@"id":@"late",@"name":@"Late",@"enabled":@YES,@"bars":@1,
                 @"startTick":@0,@"durationTicks":@(ticks),@"notes":@[]};
  engine.setBpm(120);
  engine.setClip(0,@{@"enabled":@YES,@"loop":@NO,@"bars":@1801,@"placements":@[partDoc]});
  assert(songEnd().tick==ticks&&[renderRange(@{}).failure() isEqual:@"render_horizon"]);
  engine.setBpm(121);
  assert(songEnd().tick==ticks&&!renderRange(@{}).failure());
  engine.shutdown();
 }@finally{[fs removeItemAtPath:dir error:nil];}
 puts("Offline WAV range, isolation and overwrite safety passed");
 return 0;
}}
