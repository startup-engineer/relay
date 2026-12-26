#import "../Sources/Relay/ArrangementRange.h"
#import "../Sources/Relay/Project.h"
#include <cassert>

using namespace ArrangementRange;
static NSUUID *operation;
static constexpr unsigned bar=BeatClock::bar;
static NSDictionary *region(NSString *key,unsigned at,unsigned length,unsigned offset=0){
 return @{@"id":key,@"startFrame":@(at),@"lengthFrames":@(length),@"sourceOffsetFrames":@(offset)};
}
static NSDictionary *part(NSString *key,uint64_t start){
 // A disabled sentinel checks that note coordinates and flags survive unchanged.
 return @{@"id":key,@"name":@"Sentinel",@"bars":@1,@"startTick":@(start),@"enabled":@NO,
          @"notes":@[@{@"tick":@19,@"duration":@1,@"key":@0,@"velocity":@1}]};
}
static NSDictionary *lane(NSArray *parts,unsigned bars,bool loop=false){
 return @{@"bars":@(bars),@"enabled":@YES,@"loop":@(loop),@"placements":parts};
}
static NSDictionary *track(NSString *key,NSArray *regions=nil,NSDictionary *clip=nil){
 NSMutableDictionary *t=[[RelayProject newTrack:@"/fixture.wav" kind:@"sample"] mutableCopy];
 t[@"id"]=key;
 if(regions)t[@"regions"]=regions;
 if(clip)t[@"clip"]=clip;
 return [t copy];
}
static NSDictionary *doc(NSArray *tracks,unsigned rate=48000,unsigned loop=384000){
 return @{@"tracks":tracks,@"selected":tracks[0][@"id"],@"version":@4,@"bpm":@120,
          @"arrangement":@{@"sampleRate":@(rate),@"loopFrames":@(loop)}};
}
static void reject(NSDictionary *document,Range r,NSString *code,NSArray *ids=@[@"a"],unsigned grid=0){
 Plan p=duplicate(document,ids,r,grid,operation);
 assert(!p.changes&&[p.error isEqual:code]);
}

static void mixed(){
 NSMutableDictionary *other=[region(@"other",100000,30000,150) mutableCopy];
 other[@"name"]=@"Detail";other[@"source"]=@"/extra.wav";other[@"color"]=@"#445566";
 auto audio=@[region(@"first",0,10000,25),other,region(@"adjacent",300000,100)];
 auto midi=lane(@[part(@"original",960)],2);
 auto first=track(@"a",audio,midi),second=track(@"b",nil,midi);
 auto sparse=track(@"sparse",@[region(@"earlier",1000,500)]);
 auto ignored=track(@"ignored",@[region(@"busy",180000,500)]);
 auto rows=@[first,second,sparse,ignored];
 auto project=[RelayProject read:doc(rows)];
 assert(project);
 NSDictionary *before=project.document;
 NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:before format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
 Range request{120,5042,7198};
 auto ids=@[@"sparse",@"b",@"a"];
 auto p=duplicate(before,ids,request,240,operation);
 assert(!p.error&&p.ticks.start==240&&p.ticks.end==5040&&p.ticks.destination==7200);
 assert(p.changes.count==2&&[p.changes[@"a"] count]==2&&[p.changes[@"b"] count]==1);
 assert([before isEqual:[NSPropertyListSerialization propertyListWithData:bytes options:0 format:nil error:nil]]);
 assert([project.document isEqual:before]);
 auto reordered=duplicate(doc(rows.reverseObjectEnumerator.allObjects),@[@"a",@"b",@"sparse"],request,240,operation);
 assert([p.changes isEqual:reordered.changes]);
 NSArray *r=p.changes[@"a"][@"regions"];
 assert(r.count==5&&[r[0] isEqual:audio[0]]&&[r[1] isEqual:other]&&[r[4] isEqual:audio[2]]);
 assert([r[2][@"startFrame"] intValue]==180000&&[r[2][@"lengthFrames"] intValue]==4000);
 assert([r[2][@"sourceOffsetFrames"] intValue]==6025&&![r[2][@"id"] isEqual:@"first"]);
 assert([r[3][@"startFrame"] intValue]==274000&&[r[3][@"lengthFrames"] intValue]==26000);
 for(NSString *field in @[@"sourceOffsetFrames",@"source",@"name",@"color"])assert([r[3][field] isEqual:other[field]]);
 NSDictionary *clip=p.changes[@"a"][@"clip"];
 assert([clip[@"bars"] intValue]==4&&![clip[@"loop"] boolValue]);
 NSArray *parts=clip[@"placements"];
 assert(parts.count==2&&[parts[0] isEqual:midi[@"placements"][0]]);
 assert([parts[1][@"startTick"] intValue]==7920&&![parts[1][@"id"] isEqual:@"original"]);
 for(NSString *field in @[@"name",@"enabled",@"notes",@"bars"])assert([parts[1][field] isEqual:parts[0][field]]);
 assert(![parts[1][@"id"] isEqual:p.changes[@"b"][@"clip"][@"placements"][1][@"id"]]);
 // Verify document compatibility on a private copy, never against a host.
 RelayProject *draft=[RelayProject read:before];
 assert([draft update:0 values:p.changes[@"a"]]&&[draft update:1 values:p.changes[@"b"]]);
 assert([[RelayProject read:draft.document].document isEqual:draft.document]);
 assert([project.document isEqual:before]);
 // The last lane fails after two valid drafts. No partial result escapes.
 auto bad=duplicate(before,@[@"a",@"b",@"ignored"],request,240,operation);
 assert(!bad.changes&&[bad.error isEqual:@"audio_collision"]&&[bad.track isEqual:@"ignored"]);
 auto collision=track(@"a",@[audio[0],region(r[2][@"id"],300000,100)]);
 reject(doc(@[collision]),p.ticks,@"id_conflict");
 puts("PASS: pure mixed preview, sparse tracks, trims, identity, metadata, both clocks and project round trip");
}

static void bounds(){
 auto d=doc(@[track(@"a",@[region(@"r",0,23)])],44100);
 // At 44.1 kHz and 120 BPM the first tick lasts 23 frames. Tick 16 lasts 22.
 reject(d,{0,1,16},@"audio_rounding_conflict");
 auto fits=doc(@[track(@"a",@[region(@"r",0,22)])],44100,390);
 auto result=duplicate(fits,@[@"a"],{0,1,16},0,operation);
 assert(!result.error&&[result.changes[@"a"][@"regions"][1][@"startFrame"] intValue]==368);
 assert(!duplicate(doc(@[track(@"a",@[region(@"r",0,22)])],44100,389),@[@"a"],{0,1,16},0,operation).error);
 // A rest at the end of a longer destination is also protected.
 reject(doc(@[track(@"a",@[region(@"src",368,22),region(@"dst",757,1)])],44100),{16,17,32},@"audio_collision");
 reject(d,{0,1,7000000},@"audio_range_limit");
 reject(d,{7000000,7000001,0},@"audio_range_limit");
 reject(d,{3,5,40},@"empty_range");
 reject(d,{4,3,40},@"invalid_range");
 reject(d,{1,2,40},@"invalid_range",@[@"a"],120);
 reject(d,{0,100,99},@"overlapping_ranges");
 reject(d,{0,1,UINT64_MAX},@"invalid_request");
 reject(d,{0,bar,uint64_t(UINT32_MAX/bar)*bar},@"invalid_range");
 reject(d,{0,1,2},@"invalid_request",@[]);
 reject(d,{0,1,2},@"invalid_tracks",@[@"a",@"a"]);
 reject(d,{0,1,2},@"unknown_track",@[@"missing"]);
 NSMutableDictionary *full=[track(@"a") mutableCopy];full[@"loopEnabled"]=@YES;
 reject(doc(@[full]),{0,1,2},@"full_source_loop");
 puts("PASS: absolute rounding, fractional overrun, reserved rests, invalid ranges, stable track lookup and loops");
}
static void placements(){
 auto loop=doc(@[track(@"a",nil,lane(@[part(@"late",bar)],2))]);
 auto back=duplicate(loop,@[@"a"],{bar,2*bar,0},0,operation);
 NSDictionary *clip=back.changes[@"a"][@"clip"];
 assert(![clip[@"loop"] boolValue]&&[clip[@"bars"] intValue]==2&&[clip[@"placements"] count]==2);
 assert([clip[@"placements"][0][@"startTick"] intValue]==0&&[clip[@"placements"][1][@"id"] isEqual:@"late"]);
 assert(!duplicate(loop,@[@"a"],{bar,2*bar,2*bar},0,operation).error);
 reject(loop,{2*bar,3*bar,0},@"empty_range");
 reject(loop,{bar+1,2*bar,0},@"partial_midi");
 reject(loop,{bar,2*bar-1,0},@"partial_midi");
 reject(loop,{0,bar,bar},@"midi_collision");
 auto collision=track(@"a",nil,lane(@[part(@"late",bar),part(clip[@"placements"][0][@"id"],2*bar)],3));
 reject(doc(@[collision]),{bar,2*bar,0},@"id_conflict");
 auto legacy=@{@"bars":@1,@"loop":@NO,@"enabled":@YES,@"notes":part(@"x",0)[@"notes"]};
 auto row=track(@"a",nil,legacy);
 auto normalized=midiLaneForTrack(row);
 auto authored=track(@"a",nil,normalized);
 auto compact=duplicate(doc(@[row]),@[@"a"],{0,bar,bar},0,operation);
 auto arranged=duplicate(doc(@[authored]),@[@"a"],{0,bar,bar},0,operation);
 assert(!compact.error&&[compact.changes isEqual:arranged.changes]);
 assert([compact.changes[@"a"][@"clip"][@"placements"][0][@"id"] isEqual:@"original"]);
 assert([row[@"clip"] isEqual:legacy]&&!row[@"clip"][@"placements"]);
 reject(doc(@[row]),{1,bar,bar},@"partial_midi");
 reject(doc(@[row]),{bar,2*bar,0},@"midi_collision");
 reject(doc(@[track(@"a",nil,emptyClip())]),{0,bar,bar},@"empty_range");
 // Authoring an empty placement reserves time. A draft does not.
 NSMutableDictionary *silent=[part(@"silent",0) mutableCopy];silent[@"notes"]=@[];
 assert(!duplicate(doc(@[track(@"a",nil,lane(@[silent],1))]),@[@"a"],{0,bar,bar},0,operation).error);
 NSMutableDictionary *full=[track(@"a",nil,lane(@[part(@"second",bar)],2)) mutableCopy];
 full[@"loopEnabled"]=@YES;
 auto source=doc(@[full]);
 auto ends=@{@"a":@(bar)};
 assert(!duplicate(source,@[@"a"],{bar,2*bar,2*bar},0,operation,ends).error);
 assert([duplicate(source,@[@"a"],{bar,2*bar,0},0,operation,ends).error isEqual:@"full_source_loop"]);
 assert([duplicate(source,@[@"a"],{bar-1,2*bar,2*bar},0,operation,ends).error isEqual:@"full_source_loop"]);
 auto far=doc(@[track(@"a",nil,lane(@[part(@"first",0)],1))]);
 constexpr uint64_t maxBars=UINT32_MAX/bar;
 auto last=duplicate(far,@[@"a"],{0,bar,(maxBars-1)*bar},0,operation);
 assert([last.changes[@"a"][@"clip"][@"bars"] unsignedIntValue]==maxBars);
 puts("PASS: backward placement, empty bars, partial MIDI, duplicate IDs, loop bounds and long sparse lanes");
}
static void dense(){
 NSMutableArray *rows=[NSMutableArray array];
 for(unsigned i=0;i<2048;i++)[rows addObject:region(@(i).stringValue,i*2,1)];
 auto p=duplicate(doc(@[track(@"a",rows)]),@[@"a"],{0,200,200},0,operation);
 NSArray *merged=p.changes[@"a"][@"regions"];
 assert(merged.count==4096);
 for(unsigned i=0;i<2048;i++){
  assert([merged[i] isEqual:rows[i]]);
  assert([merged[i+2048][@"startFrame"] unsignedIntValue]==5000+i*2);
 }
 [rows addObject:region(@"overflow",4096,1)];
 reject(doc(@[track(@"a",rows)]),{0,200,200},@"region_limit");
 puts("PASS: 4096 sorted regions and no oversized draft");
}
int main(){
 @autoreleasepool{
  operation=[NSUUID UUID];
  mixed();bounds();placements();dense();
 }
}
