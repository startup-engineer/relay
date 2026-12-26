#pragma once
#include <cstdint>

// Matches rust/live/src/project.rs. This interface runs on the document owner
// (loader before publication, main thread after). No render path uses it.
struct RustProject;
template<class T> struct ProjectSpan {const T *data;size_t len;};
struct ProjectInsert {
 uint8_t id[16];
 uint32_t type,subtype,manufacturer;
 bool bypass;
};
static_assert(sizeof(ProjectInsert)==32);
struct ProjectRow {
 ProjectSpan<char> id,name,source;
 double gain,pan;
 ProjectSpan<double> cuts;
 ProjectSpan<ProjectNote> notes;
 ProjectSpan<ProjectInsert> inserts;
 bool mute,solo,sample;
 uint8_t root;
 bool loopEnabled,choke;
 uint32_t bars;
 bool looping,enabled,isReturn,midi;
};
static_assert(sizeof(ProjectNote)==12&&sizeof(ProjectRow)==128);

extern "C" {
 RustProject *relay_project_create();
 RustProject *relay_project_clone(const RustProject *);
 void relay_project_destroy(RustProject *);
 bool relay_project_put(RustProject *,size_t,const ProjectRow *,bool keepClip,RustPreparedClip **);
 uint16_t relay_project_tempo(const RustProject *);
 bool relay_project_set_tempo(RustProject *,uint16_t);
 size_t relay_project_selected(const RustProject *);
 bool relay_project_select(RustProject *,size_t);
 bool relay_project_move(RustProject *,size_t,size_t);
 bool relay_project_remove(RustProject *,size_t);
}

static ProjectSpan<char> projectText(NSString *s){
 return {s.UTF8String,[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]};
}
// Rust accepts the exact values or rejects the whole edit. The immutable
// input doubles as the UI snapshot and retains opaque plug-in fields.
static bool commitRow(RustProject *project,NSUInteger index,NSDictionary *input,const Clip &schedule,bool keepClip=false,PreparedClip *out=nullptr){
 ProjectRow r{};
 NSArray *devices=input[@"inserts"];
 if(devices&&(![devices isKindOfClass:NSArray.class]||devices.count>32))return false;
 ProjectInsert effects[32];
 for(NSDictionary *d in devices){
  if(![d isKindOfClass:NSDictionary.class]||![d[@"id"] isKindOfClass:NSString.class]||
     ![d[@"name"] isKindOfClass:NSString.class]||![d[@"name"] length]||!clipFlag(d[@"bypass"])||
     !integerIn(d[@"type"],1,UINT32_MAX)||!integerIn(d[@"subtype"],1,UINT32_MAX)||
     !integerIn(d[@"manufacturer"],1,UINT32_MAX)||
     (d[@"state"]&&![d[@"state"] isKindOfClass:NSDictionary.class])||
     (d[@"overrides"]&&![d[@"overrides"] isKindOfClass:NSDictionary.class]))return false;
  for(NSString *key in d[@"overrides"]){
   NSNumber *v=d[@"overrides"][key];
   if(![key isEqual:@(uint32_t(key.longLongValue)).stringValue]||![v isKindOfClass:NSNumber.class]||
      clipFlag(v)||!std::isfinite(v.floatValue))return false;
  }
  NSUUID *uuid=[[NSUUID alloc]initWithUUIDString:d[@"id"]];
  if(!uuid)return false;
  auto &fx=effects[r.inserts.len++];
  [uuid getUUIDBytes:fx.id];
  fx.type=[d[@"type"] unsignedIntValue];fx.subtype=[d[@"subtype"] unsignedIntValue];
  fx.manufacturer=[d[@"manufacturer"] unsignedIntValue];fx.bypass=[d[@"bypass"] boolValue];
 }
 r.inserts.data=effects;
 r.id=projectText(input[@"id"]);r.name=projectText(input[@"name"]);r.source=projectText(input[@"source"]);
 r.gain=[input[@"gain"] doubleValue];r.pan=[input[@"pan"] doubleValue];
 r.mute=[input[@"mute"] boolValue];r.solo=[input[@"solo"] boolValue];
 double cuts[33];
 r.midi=[input[@"kind"] isEqual:@"midi"];
 r.isReturn=[input[@"kind"] isEqual:@"return"];
 r.sample=[input[@"kind"] isEqual:@"sample"];
 if(r.sample){
  NSArray *edges=input[@"cuts"]?:@[@0,@1];
  r.root=input[@"cuts"]?[input[@"rootKey"] unsignedCharValue]:48;
  r.loopEnabled=[input[@"loopEnabled"] boolValue];r.choke=[input[@"choke"] boolValue];
  for(NSUInteger i=0;i<edges.count;i++)cuts[i]=[edges[i] doubleValue];
  r.cuts={cuts,edges.count};
 }
 NSDictionary *clip=keepClip?nil:input[@"clip"];
 if(clip){
  r.bars=schedule.length/BeatClock::bar;
  r.looping=schedule.loop;r.enabled=schedule.enabled;
  r.notes={schedule.notes.data(),schedule.size};
 }
 RustPreparedClip *prepared=nullptr;
 if(!relay_project_put(project,index,&r,keepClip,out?&prepared:nullptr))return false;
 if(out)out->reset(prepared);
 return true;
}
