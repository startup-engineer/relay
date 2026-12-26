#pragma once
#include "TakePlacement.h"
#include <algorithm>
#include <array>

// Pure placement planning. All intervals are half-open. The caller validates
// the complete set of changed lanes before publication or history mutation.
namespace TakeMerge {
using Tick=uint64_t;
using Notes=std::vector<ProjectNote>;
constexpr Tick bar=BeatClock::bar;
constexpr Tick limit=Tick(maxLaneBars)*bar;

struct Span {
 Tick from,to;
 bool intersects(Span other)const{return from<other.to&&other.from<to;}
};
static Tick off(ProjectNote n){return Tick(n.tick)+n.duration;}

// A long held note covers at most one full turn of a pattern. Keep its
// original attack and split the gate at the wrap. Replace only needs the
// last period of tape, including the final (possibly partial) pass's rests.
struct Window {
 Tick from,to,keep;
 template<class F> void fold(Tick on,Tick end,F emit)const{
  if(!to){emit(Span{on,end});return;}
  on=std::max(on,keep);
  if(end<=on)return;
  Tick period=to-from,phase=from+(on-from)%period;
  Tick n=std::min(period,end-on),first=std::min(n,to-phase);
  emit(Span{phase,phase+first});
  if(first<n)emit(Span{from,from+n-first});
 }
};

// The clip engine has one voice per key. Preserve retriggers, clipping the
// preceding gate. Stable order makes the most recent coincident strike win.
static void normalize(Notes &notes){
 std::stable_sort(notes.begin(),notes.end(),[](ProjectNote a,ProjectNote b){return a.tick<b.tick;});
 std::array<size_t,128> last{};
 size_t written=0;
 for(auto n:notes){
  if(auto prev=last[n.key]){
   auto &prior=notes[prev-1];
   if(n.tick==prior.tick){prior=n;continue;}
   prior.duration=std::min(prior.duration,n.tick-prior.tick);
  }
  notes[written++]=n;
  last[n.key]=written;
 }
 notes.resize(written);
}

// Consume the sorted input once, passing sustained tails to the next clip.
struct Stream {
 Notes notes,tails;
 size_t cursor=0;
 Notes read(Span band){
  Notes result,next;
  auto append=[&](ProjectNote n){
   auto end=off(n),start=std::max(band.from,Tick(n.tick));
   result.push_back({unsigned(start-band.from),unsigned(std::min(end,band.to)-start),n.key,n.velocity});
   if(end>band.to)next.push_back(n);
  };
  for(auto n:tails)append(n);
  while(cursor<notes.size()&&notes[cursor].tick<band.to)append(notes[cursor++]);
  tails.swap(next);
  return result;
 }
};

static NSDictionary *mergePart(NSDictionary *part,Span band,const Notes &incoming,const std::vector<Span> &erase){
 bool replace=std::any_of(erase.begin(),erase.end(),[&](Span s){return s.intersects(band);});
 if(incoming.empty()&&!replace)return part;
 require([part[@"enabled"] boolValue],@"Enable the destination MIDI clip before recording");
 Notes notes;
 for(NSDictionary *row in part[@"notes"]){
  Tick start=band.from+[row[@"tick"] unsignedIntValue],end=start+[row[@"duration"] unsignedIntValue];
  auto keep=[&](Tick to){
   if(to>start)notes.push_back({unsigned(start-band.from),unsigned(to-start),
                             [row[@"key"] unsignedCharValue],[row[@"velocity"] unsignedCharValue]});
  };
  for(auto cut:erase){
   if(cut.from>=end)break;
   keep(cut.from);
   start=std::max(start,cut.to);
  }
  keep(end);
 }
 notes.insert(notes.end(),incoming.begin(),incoming.end());
 normalize(notes);
 require(notes.size()<=Clip::limit,@"Recording would exceed 256 notes in this clip");
 NSMutableArray *events=[NSMutableArray arrayWithCapacity:notes.size()];
 for(auto n:notes)[events addObject:@{@"tick":@(n.tick),@"duration":@(n.duration),@"key":@(n.key),@"velocity":@(n.velocity)}];
 NSMutableDictionary *result=[part mutableCopy];result[@"notes"]=events;
 return result;
}

static NSDictionary *lane(NSDictionary *row,const MidiTake &tape,Tick start,Tick length,
                           unsigned loopStart,unsigned loopEnd,bool overdub){
 NSDictionary *old=row[@"clip"];
 bool existing=hasMidi(old);
 require(!existing||[old[@"enabled"] boolValue],@"Enable the MIDI lane before placing the take");
 require(!loopEnd||(loopStart<=start&&start<loopEnd),@"Recording must start inside the selected loop");
 const auto *notes=tape.notes();
 unsigned count=tape.count();
 for(unsigned i=0;i<count;++i)length=std::max(length,off(notes[i]));
 require(length&&start<=limit&&length<=UINT32_MAX,@"Take exceeds timeline bounds");
 Tick stop=start+length;
 Window loop{loopStart,loopEnd,start};
 if(loopEnd&&!overdub)loop.keep=stop-std::min(length,Tick(loopEnd-loopStart));
 std::vector<Span> written;
 loop.fold(start,stop,[&](Span s){written.push_back(s);});
 std::sort(written.begin(),written.end(),[](Span a,Span b){return a.from<b.from;});
 Tick first=written.front().from,end=written.back().to;
 Tick laneLength=Tick([old[@"bars"] unsignedIntValue])*bar;
 require(end<=limit,@"Move the take earlier in the arrangement");
 if(overdub)written.clear();

 Stream input;
 input.notes.reserve(count);
 for(unsigned i=0;i<count;++i){
  auto n=notes[i];
  loop.fold(start+n.tick,start+off(n),[&](Span s){
   input.notes.push_back({unsigned(s.from),unsigned(s.to-s.from),n.key,n.velocity});
  });
 }
 normalize(input.notes);
 NSArray *parts=old[@"placements"];
 bool legacy=existing&&!parts;
 if(legacy)parts=@[old];
 NSMutableArray *result=[NSMutableArray array];
 Tick cursor=0;
 auto gap=[&](Tick right){
  if(cursor>=right)return;
  auto notes=input.read({cursor,right});
  if(notes.empty())return;
  // Whole-bar clips may need to begin before the punch-in to fit a gap.
  Tick left=std::max(cursor,first),stop=std::min(right,end);
  require(stop>left,@"Take is outside the destination gap");
  Tick width=(stop-left+bar-1)/bar*bar;
  require(width<=right-cursor,@"Gap too short for a whole-bar MIDI clip");
  left=std::min(left,right-width);
  for(auto &note:notes)note.tick-=unsigned(left-cursor);
  for(NSDictionary *segment in TakePlacement::segments(notes.data(),unsigned(notes.size()),left,width)){
   NSMutableDictionary *clip=[segment mutableCopy];clip[@"enabled"]=@YES;
   clip[@"id"]=NSUUID.UUID.UUIDString;clip[@"name"]=[row[@"name"] stringByAppendingString:@" Take"];
   [result addObject:clip];
  }
 };
 for(NSDictionary *part in parts){
  Tick pos=[part[@"startTick"] unsignedIntValue];
  gap(pos);
  Span band{pos,pos+midiDurationTicks(part)};
  // An overdub on one repetition must not change every other occurrence.
  // Only split an extended source when the take actually writes to it.
  Tick period=[part[@"bars"] unsignedIntValue]*bar;
  bool touched=!input.tails.empty()||(input.cursor<input.notes.size()&&input.notes[input.cursor].tick<band.to)||
      std::any_of(written.begin(),written.end(),[&](Span s){return s.intersects(band);});
  if(touched&&band.to-pos>period){
   for(Tick at=pos;at<band.to;at+=period){
    Span slice{at,std::min(at+period,band.to)};
    NSMutableDictionary *copy=[part mutableCopy];
    if(at!=pos)copy[@"id"]=NSUUID.UUID.UUIDString;
    copy[@"startTick"]=@(at);
    if(slice.to-at==period)[copy removeObjectForKey:@"durationTicks"];
    else copy[@"durationTicks"]=@(slice.to-at);
    [result addObject:mergePart(copy,slice,input.read(slice),written)];
   }
   cursor=band.to;
   continue;
  }
  auto updated=mergePart(part,band,input.read(band),written);
  if(legacy){
   if(end<=band.to)return updated;
   NSMutableDictionary *original=[updated mutableCopy];
   [original removeObjectForKey:@"loop"];
   [original addEntriesFromDictionary:@{@"name":row[@"name"],@"startTick":@0,@"id":@"original"}];
   updated=original;
  }
  [result addObject:updated];
  cursor=band.to;
 }
 gap(limit);
 if(!result.count)return old;
 NSDictionary *last=result.lastObject;
 Tick lastEnd=[last[@"startTick"] unsignedLongLongValue]+midiDurationTicks(last);
 NSMutableDictionary *out=[old mutableCopy]?:[NSMutableDictionary dictionary];
 [out removeObjectForKey:@"notes"];
 out[@"placements"]=result;out[@"enabled"]=@YES;out[@"loop"]=@NO;
 out[@"bars"]=@((std::max(laneLength,lastEnd)+bar-1)/bar);
 return out;
}
}
