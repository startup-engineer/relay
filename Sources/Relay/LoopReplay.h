#pragma once
#include "Clip.h"

struct RustReplay;
extern "C" {
 RustReplay *relay_replay_create(uint64_t);
 void relay_replay_destroy(RustReplay *);
 void relay_replay_begin(RustReplay *);
 bool relay_replay_input(RustReplay *,uint64_t,unsigned,unsigned);
 bool relay_replay_disconnect(RustReplay *,uint64_t,uint64_t);
 bool relay_replay_until(RustReplay *,uint64_t,unsigned,void *,ClipSend);
}

// The control thread provisions one monitor for the take. Only render
// touches its scheduler until retirement. Losing preview never loses tape.
class LoopReplay {
 std::unique_ptr<RustReplay,decltype(&relay_replay_destroy)> state{nullptr,relay_replay_destroy};
 std::atomic<bool> fault{false};
 uint64_t generation=0;
public:
 bool prepare(uint64_t frames){
  static std::atomic<uint64_t> serial{1};
  state.reset(relay_replay_create(frames));
  generation=serial.fetch_add(1);
  fault=false;
  return bool(state);
 }
 bool overloaded() const noexcept{return fault.load(std::memory_order_relaxed);}
 uint64_t token() const noexcept{return state&&!overloaded()?generation:0;}
 void begin() noexcept{if(token())relay_replay_begin(state.get());}
 void input(uint64_t time,unsigned slot,unsigned word) noexcept{
  if(token()&&!relay_replay_input(state.get(),time,slot,word))fault=true;
 }
 void disconnect(uint64_t time,uint64_t mask) noexcept{
  if(token()&&!relay_replay_disconnect(state.get(),time,mask))fault=true;
 }
 template<class Send>
 void until(uint64_t start,unsigned exclusive,Send send) noexcept{
  if(token()&&!relay_replay_until(state.get(),start,exclusive,&send,
    [](void *ctx,uint8_t key,uint8_t velocity,uint32_t offset){
     (*static_cast<Send *>(ctx))(key,velocity,offset);
    }))fault=true;
 }
};

// Track-owned so retirement doesn't require a final callback into a dead take.
struct ReplayVoices {
 uint64_t owner=0,held[2]{};
 void mark(unsigned key,unsigned velocity){
  auto bit=uint64_t(1)<<(key%64);
  if(velocity)held[key/64]|=bit;
  else held[key/64]&=~bit;
 }
 template<class Send>
 void sync(uint64_t token,Send send){
  if(owner==token)return;
  owner=token;
  for(unsigned i=0;i<2;++i){
   for(auto bits=held[i];bits;bits&=bits-1)send(i*64+__builtin_ctzll(bits),0,0);
   held[i]=0;
  }
 }
};
