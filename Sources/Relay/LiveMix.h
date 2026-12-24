#pragma once
#include <cstddef>

// The host owns the device buffers for one callback. Inputs are read-only,
// destinations disjoint. No Rust references survive a call.
struct RelayPeaks { float left,right; };
extern "C" RelayPeaks relay_sum(const float*,const float*,float*,float*,size_t,float,float);
extern "C" RelayPeaks relay_master(float*,float*,size_t);
