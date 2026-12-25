#pragma once

// The arrangement clock is shared by import, edits, recording and source
// offsets. Only directly playable sampler instruments require resident PCM.
namespace MediaLimits {
constexpr unsigned arrangementSeconds=3600;
constexpr unsigned residentRegionSeconds=30;
constexpr unsigned samplerSeconds=120;
}
