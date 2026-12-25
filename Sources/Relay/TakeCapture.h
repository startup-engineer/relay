#pragma once
#include "MidiTake.h"

// Only the callback touches the tape between publication and retirement.
// Readers (including the UI) see just counters while recording.
struct TakeCapture {
 MidiTake tape;
 bool started=false;
 uint64_t endFrame=0;
 std::atomic<unsigned> strikes{0},pass{0};
 std::atomic<bool> failed{false};

 struct Tap {
  TakeCapture *owner=nullptr;
  uint64_t frame=0;
  void event(unsigned slot,unsigned status,unsigned key,unsigned value,unsigned offset)const noexcept{
   if(owner)owner->tape.push(frame+offset,slot,status<<16|key<<8|value);
  }
  void disconnect(unsigned slot)const noexcept{
   if(owner)owner->tape.disconnect(frame,uint64_t(1)<<slot);
  }
  void panic()const noexcept{if(owner)owner->tape.panic(frame);}
 };
 Tap block(const Transport::Plan &plan,unsigned frames) noexcept {
  if(!plan.block.running||failed.load(std::memory_order_relaxed))return {};
  // The tap follows elapsed frames. Only the transport cursor wraps.
  auto start=started?endFrame:plan.block.start;
  unsigned current=tape.blockPass(plan,start,frames);
  if(!current){failed=true;return {};}
  pass.store(current,std::memory_order_relaxed);
  if(!started){tape.beginFrame(start);started=true;}
  endFrame=start+frames;
  return {this,start};
 }
 void report() noexcept {
  strikes.store(tape.count(),std::memory_order_relaxed);
  if(tape.overflow())failed=true;
 }
};
