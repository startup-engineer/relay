#import "../Sources/Relay/Project.h"
#include <cassert>
#include "../Sources/Relay/InsertEdit.h"
#include <chrono>

static void checkInserts(){
 RelayProject *p=[RelayProject new];
 [p add:@"a" kind:@"instrument"];[p add:@"b" kind:@"sample"];
 auto device=[](){return @{@"id":NSUUID.UUID.UUIDString,@"type":@0x61756678,@"subtype":@42,
   @"manufacturer":@1,@"name":@"Filter",@"bypass":@NO,@"state":@{@"data":[NSData data]}};};
 auto a=device(),b=device();
 assert(([p update:0 values:@{@"inserts":@[a,b]}]));
 auto moved=planInsert(@[a,b],@"move",a[@"id"],@{@"index":@1});
 auto bypass=planInsert(moved.order,@"bypass",a[@"id"],@{@"bypass":@YES});
 auto restored=planInsert(bypass.order,bypass.inverse[@"action"],a[@"id"],bypass.inverse);
 assert([restored.order isEqual:moved.order]);
 auto original=planInsert(restored.order,moved.inverse[@"action"],a[@"id"],moved.inverse);
 assert([original.order isEqual:p.tracks[0][@"inserts"]]);
 auto before=p.document;
 assert([p.formatVersion isEqual:@5]&&[[RelayProject read:before].document isEqual:before]);
 assert((![p update:1 values:@{@"inserts":@[a]}]));
 assert((![p update:0 values:@{@"inserts":@[a,a]}]));
 NSMutableDictionary *bad=[a mutableCopy];bad[@"subtype"]=@123;
 assert((![p update:0 values:@{@"inserts":@[bad]}]));
 assert([p.document isEqual:before]);
 bad[@"subtype"]=@42;bad[@"bypass"]=@YES;
 assert(([p update:0 values:@{@"inserts":@[b,bad]}]));
 assert([p.tracks[0][@"inserts"][1][@"id"] isEqual:a[@"id"]]);
 NSMutableDictionary *legacy=[before mutableCopy];legacy[@"version"]=@4;
 assert(![RelayProject read:legacy]);
 assert([p update:0 values:@{@"inserts":NSNull.null}]&&[p.formatVersion isEqual:@2]);
 puts("PASS: insert identity, order, bypass, versioning and rejected edits");
}
static void checkDocuments(){
 checkInserts();
 NSDictionary *sample=[RelayProject newTrack:@"/tmp/é.wav" kind:@"sample"];
 NSDictionary *legacy=@{@"version":@1,@"selected":sample[@"id"],@"tracks":@[sample]};
 RelayProject *p=[RelayProject read:legacy];
 assert(p.bpm==120&&p.selectedIndex==0&&!p.tracks[0][@"clip"]);
 NSMutableData *blob=[NSMutableData dataWithBytes:"a\0b" length:3];
 auto state=@{@"data":blob};
 auto overrides=@{@"12":@0.625};
 [p add:@"Instrument 🎛" kind:@"instrument"];
 assert(([p update:1 values:@{@"state":state,@"overrides":overrides}]));
 NSData *saved=[blob copy];
 [blob setLength:0];
 assert([p.tracks[1][@"state"][@"data"] isEqual:saved]);
 NSData *data=[NSPropertyListSerialization dataWithPropertyList:p.document format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
 NSDictionary *doc=[NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
 assert([[RelayProject read:doc].document isEqual:p.document]);
 if(const char *path=getenv("RELAY_TEST_PROJECT")){
  NSDictionary *source=[NSDictionary dictionaryWithContentsOfFile:@(path)];
  RelayProject *real=[RelayProject read:source];
  assert(real&&[[RelayProject read:real.document].document isEqual:real.document]);
  if([source[@"version"] intValue]==2)assert([real.document isEqual:source]);
  printf("PASS: %lu tracks round-tripped from RELAY_TEST_PROJECT\n",real.tracks.count);
 }
}

static void checkPlacements(){
 RelayProject *p=[RelayProject new];[p add:@"test" kind:@"instrument"];
 NSMutableArray *parts=[NSMutableArray array];
 for(unsigned i=0;i<1024;i++){
  [parts addObject:@{@"id":@(i).stringValue,@"name":@"Test",@"startTick":@(i*2*BeatClock::bar),
   @"bars":@1,@"enabled":@YES,@"notes":@[@{@"tick":@0,@"duration":@1,@"key":@0,@"velocity":@1}]}];
 }
 auto lane=@{@"bars":@2048,@"enabled":@YES,@"loop":@NO,@"placements":parts};
 PreparedClip schedule;
 assert([p update:0 values:@{@"clip":lane} preparedClip:&schedule]&&schedule);
 assert([p.formatVersion intValue]==4&&[[RelayProject read:p.document].document isEqual:p.document]);
 auto before=p.document;
 NSMutableDictionary *old=[before mutableCopy],*oldRow=[p.tracks[0] mutableCopy],*oldLane=[lane mutableCopy];
 oldLane[@"loop"]=@YES;oldRow[@"clip"]=oldLane;old[@"tracks"]=@[oldRow];
 auto migrated=[RelayProject read:old];
 assert([migrated.document isEqual:before]&&[oldLane[@"loop"] boolValue]);
 parts[1]=parts[0];
 PreparedClip rejected;
 assert(![p update:0 values:@{@"clip":lane} preparedClip:&rejected]&&!rejected&&[p.document isEqual:before]);
 ClipPlayer player;player.publishPrepared(schedule);
 BeatClock clock{48000,120};
 unsigned count=0;
 auto send=[&](unsigned key,unsigned velocity,unsigned offset){
  assert(key==0&&velocity==1-count&&offset==count*25);count++;
 };
 player.begin({clock.frame(2046*BeatClock::bar),true,true,120},48000,false,send);
 player.until(64,send);assert(count==2);
 puts("PASS: 1024 independent MIDI placements, immutable document, long seek and precise release");
 NSMutableDictionary *phrase=[p.tracks[0][@"clip"][@"placements"][0] mutableCopy];
 phrase[@"notes"]=@[@{@"tick":@10,@"duration":@90,@"key":@60,@"velocity":@90}];
 phrase[@"durationTicks"]=@(2*BeatClock::bar+20);
 auto linear=@{@"bars":@3,@"loop":@NO,@"enabled":@YES,@"placements":@[phrase]};
 Clip repeated;
 assert(decodeClip(linear,repeated)&&repeated.size==3&&!repeated.loop);
 assert(repeated.notes[1].tick==BeatClock::bar+10&&repeated.notes[2].duration==10);
 assert([p update:0 values:@{@"clip":linear}]&&[[RelayProject read:p.document].document isEqual:p.document]);
 phrase[@"durationTicks"]=@10;
 Clip trimmed;
 assert(decodeClip(linear,trimmed)&&!trimmed.size&&[phrase[@"notes"] count]==1);
 puts("PASS: bounded MIDI source repeat, clipped release and non-destructive trim");
}
static void checkDenseEdits(){
 RelayProject *p=[RelayProject new];
 [p add:@"test" kind:@"instrument"];
 NSMutableArray *notes=[NSMutableArray array];
 for(unsigned i=0;i<Clip::limit;i++)
  [notes addObject:@{@"tick":@(i),@"duration":@1,@"key":@0,@"velocity":@1}];
 NSMutableDictionary *clip=[emptyClip() mutableCopy];clip[@"notes"]=notes;
 assert([p update:0 values:@{@"clip":clip}]);
 [notes removeAllObjects];
 assert([p.tracks[0][@"clip"][@"notes"] count]==Clip::limit);
 auto start=std::chrono::steady_clock::now();
 for(unsigned i=0;i<500;i++)@autoreleasepool{
  assert([p update:0 values:@{@"gain":@(i/500.0)}]);
 }
 auto elapsed=std::chrono::steady_clock::now()-start;
 printf("500 dense track gain edits: %.2f ms\n",std::chrono::duration<double,std::milli>(elapsed).count());
 assert([p.tracks[0][@"clip"][@"notes"] count]==Clip::limit);
 ClipPlayer player;
 NSDictionary *dense=p.tracks[0][@"clip"];
 NSDictionary *patch=@{@"clip":dense};
 start=std::chrono::steady_clock::now();
 for(unsigned i=0;i<100;i++)@autoreleasepool{
  PreparedClip next;
  assert([p update:0 values:patch preparedClip:&next]);
  assert(next);
  player.publishPrepared(next);
 }
 elapsed=std::chrono::steady_clock::now()-start;
 printf("100 dense MIDI edits and publication: %.2f ms\n",std::chrono::duration<double,std::milli>(elapsed).count());
 // The document keeps one source, while playback projects 32,768 notes.
 auto part=@{@"id":@"p",@"name":@"Dense",@"startTick":@0,@"durationTicks":@(128*BeatClock::bar),
             @"bars":@1,@"enabled":@YES,@"notes":dense[@"notes"]};
 auto repeated=@{@"clip":@{@"bars":@128,@"loop":@NO,@"enabled":@YES,@"placements":@[part]}};
 start=std::chrono::steady_clock::now();
 for(unsigned i=0;i<40;i++)@autoreleasepool{
  PreparedClip next;
  assert([p update:0 values:repeated preparedClip:&next]&&next);
  player.publishPrepared(next);
 }
 elapsed=std::chrono::steady_clock::now()-start;
 printf("40 repeated MIDI edits and publication: %.2f ms\n",std::chrono::duration<double,std::milli>(elapsed).count());
 PreparedClip clear;
 assert([p update:0 values:@{@"clip":NSNull.null} preparedClip:&clear]&&clear);
 player.publishPrepared(clear);
 assert(!p.tracks[0][@"clip"]);
}

int main(){@autoreleasepool{
 checkDocuments();checkPlacements();checkDenseEdits();
 RelayProject *p=[RelayProject new];
 assert([RelayProject read:p.document]);
 auto a=[p add:@"Serum2" kind:@"instrument"];
 auto b=[p add:@"/tmp/example.wav" kind:@"sample"];
 assert([p update:0 values:@{@"mute":@YES}]);
 assert([p update:1 values:@{@"pan":@-0.5}]);
 auto doc=p.document;
 assert([p update:1 values:@{@"pan":@1}]);
 auto q=[RelayProject read:doc];
 assert(q.tracks.count==2&&[q.selected isEqual:b[@"id"]]);
 assert([q.tracks[0][@"mute"] boolValue]&&[q.tracks[1][@"pan"] floatValue]==-0.5);
 assert(![q update:0 values:@{@"id":b[@"id"]}]);
 assert(![p update:0 values:@{@"gain":@2}]);
 assert(![q append:a]);
 assert([q.document isEqual:doc]);
 NSMutableDictionary *bad=[doc mutableCopy];
 bad[@"tracks"]=@[a,a];assert(![RelayProject read:bad]);
 [q move:1 to:0];assert(q.selectedIndex==0);
 [q remove:0];assert([q.selected isEqual:a[@"id"]]);
 [q remove:0];assert(q.selectedIndex==NSNotFound);
 assert([q.selected isEqual:@""]);
 assert([doc[@"tracks"] count]==2);
 MixChannel x,y;float v=1,l=0,r=0;x.gain=.5;y.gain=.25;y.pan=1;
 x.sum(&v,&v,&l,&r,1,false);y.sum(&v,&v,&l,&r,1,false);
 assert(l==.5&&r==.75);
 assert(x.meters[0].drain()==.5&&x.meters[1].drain()==.5);
 assert(y.meters[0].drain()==0&&y.meters[1].drain()==.25);
 MeterPeak capture;
 capture.publish(.75f);capture.publish(.01f);
 assert(capture.drain()==.75f&&capture.drain()==0);
 x.mute=true;x.sum(&v,&v,&l,&r,1,false);assert(l==.5);
 y.sum(&v,&v,&l,&r,1,true);assert(r==.75);
 assert(x.meters[0].drain()==0&&y.meters[1].drain()==0);
 y.solo=true;y.sum(&v,&v,&l,&r,1,true);assert(r==1);
 puts("PASS: track identities, project round trip, invalid data, stereo mix, pan, mute, solo");
}}
