#pragma once
#include <atomic>
#include <cstdint>

// One Core MIDI port feeds each queue. Only the audio thread touches held notes.
struct MidiInbox {
 static constexpr unsigned capacity=2048;
 uint32_t events[capacity]{};
 std::atomic<unsigned> head{0},tail{0};
 std::atomic<bool> panic{false};
 std::atomic_flag writing=ATOMIC_FLAG_INIT;
 std::atomic<unsigned> on{0},off{0},drops{0},failures{0};
 bool held[16][128]{};
 unsigned channels=0;
 void push(uint32_t w){
  if(writing.test_and_set()){++drops;panic=true;return;}
  unsigned h=head.load();
  if(h-tail.load()>=capacity){++drops;panic=true;}
  else{events[h%capacity]=w;head=h+1;}
  writing.clear();
 }
 template<class Send> void drain(Send send){
  auto emit=[&](unsigned s,unsigned d,unsigned v){
   if(send(s,d,v)){++failures;panic=true;return false;}
   return true;
  };
  unsigned end=head.load();
  if(panic.exchange(false)){
   tail=end;
   for(unsigned c=0;c<16;c++)if(channels&(1u<<c)){
    emit(176+c,64,0);emit(176+c,66,0);
    for(unsigned n=0;n<128;n++)if(held[c][n]){
     if(emit(128+c,n,0))held[c][n]=false;
    }
    emit(176+c,123,0);emit(176+c,120,0);
   }
   return;
  }
  for(unsigned i=tail.load();i!=end;i++){
   auto w=events[i%capacity];
   unsigned status=(w>>16)&255,c=status&15,key=(w>>8)&127,v=w&127;
   channels|=1u<<c;
   if((status&240)==144&&!v)status=128+c;
   if((status&240)==144){
    if(held[c][key])emit(128+c,key,0);
    held[c][key]=true;++on;
   }
   if(emit(status,key,v)&&(status&240)==128){held[c][key]=false;++off;}
  }
  tail=end;
 }
};
