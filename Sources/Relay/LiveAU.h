#pragma once
#include <AudioToolbox/AudioToolbox.h>

// Borrow an initialized AU and two non-overlapping channels for one call.
// Only read samples on status 0. A silent block (1) needs no summation.
extern "C" OSStatus relay_au_render(AudioUnit, const AudioTimeStamp *, unsigned frames,
                                    float *left, float *right);
extern "C" OSStatus relay_au_midi(AudioUnit, unsigned status, unsigned key,
                                  unsigned value, unsigned offset);
