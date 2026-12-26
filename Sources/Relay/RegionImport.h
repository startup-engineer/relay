#pragma once
// Import the stem form of the interchange. Never read the referenced project
// or combine a sliced file with an offset into its parent.
inline RelayProject *importRegions(NSData *bytes){
 NSDictionary *doc=bytes?[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil]:nil;
 require([doc isKindOfClass:NSDictionary.class]&&validArrangement(doc)&&
         integerIn(doc[@"bpm"],30,300)&&integerIn(doc[@"ppq"],960,960)&&
         integerIn(doc[@"loopFrames"],1,frameLimit(doc))&&integerIn(doc[@"loopTicks"],1,UINT32_MAX),@"Invalid arrangement timing");
 unsigned hz=[doc[@"sampleRate"] unsignedIntValue],bpm=[doc[@"bpm"] unsignedIntValue];
 BeatClock clock{double(hz),double(bpm)};
 unsigned ticks=[doc[@"loopTicks"] unsignedIntValue];
 require(clock.frame(ticks)==[doc[@"loopFrames"] unsignedIntValue],@"Loop ticks and frames disagree");
 NSArray *tracks=doc[@"tracks"];
 require([tracks isKindOfClass:NSArray.class]&&tracks.count&&tracks.count<=32,@"Expected 1–32 tracks");
 auto p=[RelayProject new];p.bpm=bpm;
 p.arrangement=linearArrangement(hz);
 for(NSDictionary *t in tracks){
  require([t isKindOfClass:NSDictionary.class]&&regionString(t[@"id"])&&regionString(t[@"name"])&&
          [t[@"source"] isKindOfClass:NSString.class]&&[t[@"source"] isAbsolutePath]&&
          [t[@"regions"] isKindOfClass:NSArray.class]&&[t[@"regions"] count]<=4096&&
          clipFlag(t[@"mute"])&&clipFlag(t[@"solo"]),@"Invalid arrangement track");
  NSMutableArray *regions=[NSMutableArray array];
  for(NSDictionary *r in t[@"regions"]){
   require([r isKindOfClass:NSDictionary.class]&&integerIn(r[@"startTick"],0,ticks-1)&&
           integerIn(r[@"durationTicks"],1,ticks),@"Invalid region ticks");
   uint64_t a=[r[@"startTick"] unsignedIntValue],b=a+[r[@"durationTicks"] unsignedIntValue];
   require(b<=ticks&&integerIn(r[@"startFrame"],0,UINT32_MAX)&&integerIn(r[@"lengthFrames"],1,UINT32_MAX)&&
           clock.frame(a)==[r[@"startFrame"] unsignedIntValue]&&clock.frame(b)-clock.frame(a)==[r[@"lengthFrames"] unsignedIntValue]&&
           integerIn(r[@"sourceOffsetFrames"],0,hz*MediaLimits::arrangementSeconds),@"Region ticks and frames disagree");
   NSMutableDictionary *item=[@{@"id":r[@"id"]?:NSUUID.UUID.UUIDString,@"name":r[@"name"]?:t[@"name"],
                        @"startFrame":r[@"startFrame"],@"lengthFrames":r[@"lengthFrames"],
                        @"sourceOffsetFrames":r[@"sourceOffsetFrames"]} mutableCopy];
   if(r[@"source"])item[@"source"]=r[@"source"];
   [regions addObject:item];
  }
  NSMutableDictionary *row=[[t dictionaryWithValuesForKeys:@[@"id",@"name",@"source",@"gain",@"pan",@"mute",@"solo"]] mutableCopy];
  if(StreamMedia::exceedsSampler(t[@"source"])){
   row[@"source"]=audioLaneSource;
   for(NSMutableDictionary *item in regions)if(!item[@"source"])item[@"source"]=t[@"source"];
  }
  row[@"kind"]=@"sample";row[@"regions"]=regions;
  require([p append:row],@"Invalid mixer settings or duplicate track");
 }
 p.selected=p.tracks.firstObject[@"id"];
 return p;
}
