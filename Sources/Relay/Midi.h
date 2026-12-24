#pragma once
#include <atomic>
#include <cstdint>

#include "Scheduler.h"
struct MidiInbox : Scheduler {
 std::atomic<unsigned> on{0},off{0},failures{0};
 bool held[16][128]{};
 unsigned channels=0;
 template<class Send> void drain(MidiBlock block,Send send){
  unsigned offset=0;
  auto emit=[&](unsigned s,unsigned d,unsigned v){
   if(send(s,d,v,offset)){++failures;panic=true;return false;}
   return true;
  };
  if(panic.exchange(false)){
   discard();
   for(unsigned c=0;c<16;c++)if(channels&(1u<<c)){
    emit(176+c,64,0);emit(176+c,66,0);
    for(unsigned n=0;n<128;n++)if(held[c][n]){
     if(emit(128+c,n,0))held[c][n]=false;
    }
    emit(176+c,123,0);emit(176+c,120,0);
   }
   return;
  }
  dispatch(block,[&](MidiEvent event,unsigned frame){
   offset=frame;
   auto w=event.word;
   unsigned status=(w>>16)&255,c=status&15,key=(w>>8)&127,v=w&127;
   channels|=1u<<c;
   if((status&240)==144&&!v)status=128+c;
   if((status&240)==144){
    if(held[c][key])emit(128+c,key,0);
    held[c][key]=true;++on;
   }
   if(emit(status,key,v)&&(status&240)==128){held[c][key]=false;++off;}
  });
 }
};
