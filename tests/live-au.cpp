// Exercise Relay's Rust ABI with a real AUv2, without opening audio or MIDI devices.
#include "../Sources/Relay/LiveAU.h"
#include <cassert>
#include <cmath>
#include <cstdio>

int main() {
    AudioComponentDescription desc = {
        kAudioUnitType_MusicDevice, kAudioUnitSubType_Sampler, kAudioUnitManufacturer_Apple, 0, 0
    };
    auto component = AudioComponentFindNext(nullptr, &desc);
    assert(component);
    AudioUnit unit = nullptr;
    assert(!AudioComponentInstanceNew(component, &unit));
    AudioStreamBasicDescription stream = {
        44100, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        4, 1, 4, 2, 32, 0
    };
    assert(!AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                 0, &stream, sizeof(stream)));
    assert(!AudioUnitInitialize(unit));
    constexpr unsigned n = 512;
    float left[n + 1]{}, right[n + 1]{};
    left[n] = right[n] = 1234;
    AudioTimeStamp ts{};
    ts.mFlags = kAudioTimeStampSampleTimeValid;
    assert(relay_au_render(unit, nullptr, n, left, right) == kAudio_ParamError);
    assert(relay_au_render(unit, &ts, n, left, left + 1) == kAudio_ParamError);
    assert(relay_au_render(unit, &ts, 8193, left, right) == kAudioUnitErr_TooManyFramesToProcess);
    assert(relay_au_midi(unit, 0xb0, 123, 128, 0) == kAudio_ParamError);
    for (int i = 0; i < 32; ++i) {
        ts.mSampleTime = n * i;
        assert(!relay_au_midi(unit, 0xb0, 123, 0, n - 1));
        auto result = relay_au_render(unit, &ts, n, left, right);
        assert(result == 0 || result == 1);
        if (!result) {
            for (unsigned j = 0; j < n; ++j)
                assert(std::isfinite(left[j]) && std::isfinite(right[j]));
        }
        assert(left[n] == 1234 && right[n] == 1234);
    }
    assert(!AudioUnitUninitialize(unit));
    assert(!AudioComponentInstanceDispose(unit));
    puts("PASS: Apple AUSampler offline, 32 stereo blocks, last-frame MIDI, guard samples");
}
