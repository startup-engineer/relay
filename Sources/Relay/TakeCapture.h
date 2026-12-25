#pragma once
#include "MidiTake.h"
#include "LoopReplay.h"

// Only the callback touches the tape between publication and retirement.
// Readers (including the UI) see just counters while recording.
struct TakeCapture {
 bool replace=false;
 LoopReplay replay;
 bool prepareReplay(uint64_t frames){return replay.prepare(frames);}
 MidiTake tape;
 bool started=false;
 uint64_t endFrame=0;
 std::atomic<unsigned> strikes{0},pass{0};
 std::atomic<bool> failed{false};

 struct Tap {
  TakeCapture *owner=nullptr;
  uint64_t frame=0;
  void event(unsigned slot,unsigned status,unsigned key,unsigned value,unsigned offset)const noexcept{
   if(!owner)return;
   auto word=status<<16|key<<8|value;
   owner->tape.push(frame+offset,slot,word);
   owner->replay.input(frame+offset,slot,word);
  }
  void disconnect(unsigned slot)const noexcept{
   if(!owner)return;
   auto mask=uint64_t(1)<<slot;
   owner->tape.disconnect(frame,mask);
   owner->replay.disconnect(frame,mask);
  }
  void panic()const noexcept{
   if(!owner)return;
   owner->tape.panic(frame);
   owner->replay.disconnect(frame,UINT64_MAX);
  }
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
