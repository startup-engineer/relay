#pragma once
#include <cstddef>
#include <cstdint>
#include <memory>

struct RelayStream;
extern "C" {
RelayStream *relay_stream_open(int fd, uint64_t offset, unsigned frames);
void relay_stream_close(RelayStream *);
bool relay_stream_read(const RelayStream *, unsigned start, float *l, float *r, unsigned frames);
void relay_stream_prefetch(const RelayStream *, unsigned start);
bool relay_stream_ready(const RelayStream *, unsigned start, unsigned frames);
uint64_t relay_stream_misses(const RelayStream *);
bool relay_stream_failed(const RelayStream *);
size_t relay_stream_storage(const RelayStream *);
}

// The control thread owns the descriptor and the lifetime of this handle.
// Open duplicates fd. A successful open queues the first pages but never
// waits for them. A read miss zeroes only the unavailable portion.
class StreamReader {
 std::unique_ptr<RelayStream,decltype(&relay_stream_close)> stream{nullptr,relay_stream_close};
public:
 bool open(int fd,uint64_t offset,unsigned frames){
  stream.reset(relay_stream_open(fd,offset,frames));
  return bool(stream);
 }
 bool read(unsigned start,float *l,float *r,unsigned count)const noexcept{
  return relay_stream_read(stream.get(),start,l,r,count);
 }
 void prefetch(unsigned start)const noexcept{
  if(stream)relay_stream_prefetch(stream.get(),start);
 }
 bool ready(unsigned start,unsigned count)const noexcept{
  return stream&&relay_stream_ready(stream.get(),start,count);
 }
 bool failed()const noexcept{return !stream||relay_stream_failed(stream.get());}
 uint64_t misses()const noexcept{return stream?relay_stream_misses(stream.get()):0;}
 size_t storageBytes()const noexcept{return stream?relay_stream_storage(stream.get()):0;}
};
