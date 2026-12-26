#pragma once

struct SongEnd {uint64_t frame,tick;};
extern "C" SongEnd relay_song_end(double rate,uint16_t bpm,uint64_t audio,uint64_t musical);

// Placements are ordered and disjoint. The lane's capacity can extend
// beyond the last enabled placement, whose duration includes trailing rests.
static uint64_t midiEndTick(NSDictionary *clip){
 if(![clip[@"enabled"] boolValue]||!hasMidi(clip))return 0;
 if(!clip[@"placements"])return midiDurationTicks(clip);
 for(NSDictionary *part in [clip[@"placements"] reverseObjectEnumerator])
  if([part[@"enabled"] boolValue])return [part[@"startTick"] unsignedLongLongValue]+midiDurationTicks(part);
 return 0;
}

// Read the compiled timeline on the control thread. Mute, solo, selection and
// the transport loop affect audition, never the arrangement's boundaries.
static SongEnd songEnd(){
 uint64_t audio=0,musical=0;
 for(unsigned i=0;i<engine.voices.size();++i){
  auto &track=*engine.voices[i];
  if(!track.regions.spans.empty())audio=std::max<uint64_t>(audio,track.regions.spans.back().end);
  if(track.playing)audio=std::max<uint64_t>(audio,track.length());
  NSDictionary *row=engine.project.tracks[i];
  for(NSDictionary *lane in row[@"automation"])
   if([lane[@"enabled"] boolValue])
    musical=std::max<uint64_t>(musical,[[lane[@"points"] lastObject][@"tick"] unsignedIntValue]);
  musical=std::max(musical,midiEndTick(row[@"clip"]));
 }
 return relay_song_end(rate,engine.project.bpm,audio,musical);
}
