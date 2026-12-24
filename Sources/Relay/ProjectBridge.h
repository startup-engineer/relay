#pragma once
#include <cstdint>

// Matches rust/live/src/project.rs. This interface runs on the document owner
// (loader before publication, main thread after). No render path uses it.
struct RustProject;
template<class T> struct ProjectSpan {const T *data;size_t len;};
struct ProjectNote {uint32_t tick,duration;uint8_t key,velocity;};
struct ProjectRow {
 ProjectSpan<char> id,name,source;
 double gain,pan;
 ProjectSpan<double> cuts;
 ProjectSpan<ProjectNote> notes;
 bool mute,solo,sample;
 uint8_t root;
 bool loopEnabled,choke;
 uint8_t bars;
 bool looping,enabled;
};
static_assert(sizeof(ProjectNote)==12&&sizeof(ProjectRow)==112);

extern "C" {
 RustProject *relay_project_create();
 void relay_project_destroy(RustProject *);
 bool relay_project_put(RustProject *,size_t,const ProjectRow *,bool keepClip);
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
static bool commitRow(RustProject *project,NSUInteger index,NSDictionary *input,bool keepClip=false){
 ProjectRow r{};
 r.id=projectText(input[@"id"]);r.name=projectText(input[@"name"]);r.source=projectText(input[@"source"]);
 r.gain=[input[@"gain"] doubleValue];r.pan=[input[@"pan"] doubleValue];
 r.mute=[input[@"mute"] boolValue];r.solo=[input[@"solo"] boolValue];
 double cuts[33];
 ProjectNote notes[Clip::limit];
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
  r.bars=[clip[@"bars"] unsignedCharValue];
  r.looping=[clip[@"loop"] boolValue];r.enabled=[clip[@"enabled"] boolValue];
  NSUInteger n=0;
  for(NSDictionary *note in clip[@"notes"]){
   notes[n++]={[note[@"tick"] unsignedIntValue],[note[@"duration"] unsignedIntValue],
               [note[@"key"] unsignedCharValue],[note[@"velocity"] unsignedCharValue]};
  }
  r.notes={notes,n};
 }
 return relay_project_put(project,index,&r,keepClip);
}
