#pragma once
#include <cstdint>

struct RelayAudioWriter;
extern "C" {
RelayAudioWriter *relay_writer_start(const char *, unsigned);
bool relay_writer_push(const RelayAudioWriter *,const float *,const float *,unsigned);
uint64_t relay_writer_frames(const RelayAudioWriter *);
bool relay_writer_failed(const RelayAudioWriter *);
bool relay_writer_close(RelayAudioWriter *,bool);
}

// Only push (one producer) and readback may run while attached. Detach at a
// render boundary before finishing, cancelling or destroying on a worker.
class AudioWriter {
 RelayAudioWriter *handle=nullptr;
 uint64_t total=0;
 bool fault=false;
public:
 AudioWriter()=default;
 AudioWriter(const AudioWriter&)=delete;
 AudioWriter& operator=(const AudioWriter&)=delete;
 ~AudioWriter(){cancel();}
 bool start(const char *finalWavPath,unsigned hz){
  if(handle)return false;
  handle=relay_writer_start(finalWavPath,hz);
  total=0;
  fault=!handle;
  return !fault;
 }
 bool push(const float *left,const float *right,unsigned n) noexcept{
  return handle&&relay_writer_push(handle,left,right,n);
 }
 uint64_t frames() const noexcept{return handle?relay_writer_frames(handle):total;}
 bool failed() const noexcept{return handle?relay_writer_failed(handle):fault;}
 bool finish(){
  if(!handle)return false;
  total=frames();
  fault=!relay_writer_close(handle,false);
  handle=nullptr;
  return !fault;
 }
 void cancel(){
  if(handle)relay_writer_close(handle,true);
  handle=nullptr;
 }
};
