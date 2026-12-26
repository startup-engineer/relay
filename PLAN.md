# Relay implementation plan

[Product roadmap](ROADMAP.md) · [Control API](CONTROL.md) · [Arrangement edit contract](docs/arrangement-edits.md)

## Production checkpoint

### Desktop editing

The [keyboard guide](README.md#edit-with-the-keyboard) covers explicit edit targets, navigation and Create. The window uses a pinned sidebar and derives timeline width from the content bounds. MIDI-only tracks can record, edit and persist notes. Instrument assignment remains separate work. Next, define a track and tick insertion point, then implement arrangement clipboard and selection-aware edits.

Performance against `4b7df4b` on this Mac. Six alternating benchmark pairs recorded two deadline misses on the baseline and one on the candidate. A separate resize worktree test during compilation also recorded a miss. Full-workload p99 at 64 frames increased from 18.52 to 20.67 µs and at 128 frames decreased from 30.29 to 29.19 µs. The baseline and candidate desktop suites exercise different interactions. In eight further offscreen pairs with the new gesture checks excluded from the timing setup, median play/pause pair p95 changed from 47.8 to 47.1 µs, median worst scroll step from 10.49 to 10.40 ms, and 32-track reload from 13.84 to 14.02 ms. New 32-track resize layout took 0.69 ms per step at the median. These measurements exclude onscreen compositing. Recheck frame gaps during live resizing and third-party plug-in keyboard focus on hardware.

### Arrangement model

Keep three responsibilities separate. The arrangement owns finite placements. A clip maps its local time to its source. The transport can wrap playback and recording over an independent range. Derive song end from the compiled audio edges, enabled source passes, MIDI placements and automation endpoints. Never infer it from a viewport, loop or mute state. Use the exact frame for full export and the enclosing tick for display. See [control reference](CONTROL.md).

Keep repeat boundaries in project frames and round each absolute edge at the device rate. Compare split and unsplit audio at different rates in the region tests. Run `build/benchmark --repeats` for the 32-track short-repeat stress test. MIDI edits share a placement view, including legacy patterns at zero. The project test times both compact and repeated MIDI edits through publication.

Performance checkpoint against `0f97596`. In 12 alternating pairs, 40 edits of a 32,768-note projection took 31.73 → 25.91 ms median. Eight short-repeat pairs at 128 frames on 32 tracks held at 3.46 µs median for matching rates. Correct cross-rate boundaries cost 3.50 → 4.46 µs with 17-frame windows. The standard six-pair benchmark had no misses. For the 32-track, 61-send graph we also extended the timing loop from 500 to 5,000 blocks per case. Across 12 pairs at 64, 128 and 256 frames with and without automation, median p99 times changed by −2.9% to +2.4%. The candidate missed two of 360,000 deadlines, both with automation in the first six pairs. The baseline missed none. The reverse-order rerun had no misses. Track these outliers in future runs. Offline timings cannot verify live device deadlines.

Relay includes the [device chain](docs/device-chains.md) and all four [automation phases](docs/automation.md). Rust is the sole engine. AppKit, Core Audio, Core MIDI and AUv2 integration remain in the macOS host. Keep producer and agent workflows on the same project, revision and undo path.

Switchback verification covered six lanes across two tracks, seek, playback, save and reopen. Gain, pan and send ran at sample resolution. ValhallaVintageVerb accepted scheduled ramps. AULowpass and Decapitator updated per block. Master output was nonzero with no reported render errors or overruns. This check did not evaluate sound quality or physical MIDI input.

Keep these measurements as comparison points. Rerun the same fixtures on the same machine before drawing conclusions about a new build.

| Fixture | Before | After |
|---|---:|---:|
| 32 tracks, 61 sends, 128 frames, median p99 callback | 47.50 µs | 46.75 µs |
| Same graph with 125 active mixer lanes | — | 90.95 µs |
| Reload 32 track strips | 10.72 ms | 10.62 ms |
| Draw 64 visible points out of 32,768 at 2× | — | 0.70 ms/frame |

Six alternating runs informed the comparisons. The candidate missed no deadlines in the audio benchmarks. Cold project opening and uncached waveform rendering remain [separate investigations](https://github.com/startup-engineer/relay/issues/7).

## Engineering backlog during production

### 1. Warp and stretch arrangement audio

[Warp timing](rust/src/warp.rs), [stereo rendering](rust/live/src/stretch.rs), version 7 persistence, tempo follow and native marker gestures are implemented. The [control contract](CONTROL.md#audio-warping) covers the three modes and original source references. Worker-prepared renders share audio and waveform storage with standard regions. Resource accounting includes their temporary backing.

The [listening bench](tests/listen/README.md) now covers ordinary and extreme ratios. Keep external algorithms out of the shipping build pending a production use case. Automatic tempo and downbeat detection and measuring the cost of rebuilding derived media on reopen remain open. Keep unwarped sources sample-accurate. Use the same prepared schedules for bounce and export.

### 2. Advanced MIDI editing

1. Marquee selection and group move, resize, duplicate and delete.
2. Velocity lane, single-note adjustments and ramps.
3. Quantization strength, swing and note-end handling.
4. Repeatable humanization with seeded timing and velocity variation.

Preview from the original notes and commit each gesture as one undoable edit. Preserve note identities and test chords, overlaps, clip boundaries and UI/API parity.

### 3. Render mixes and stems, then freeze

For [#31](https://github.com/startup-engineer/relay/issues/31), the [named worker](CONTROL.md#named-sessions) renders the whole song or a tick range through the playback graph to a new stereo WAV. [Check export limits](CONTROL.md#headless-mix-render) before starting work. Editing can extend beyond the first hour. Rendering currently starts the graph at zero and requires an end within the first hour. High sample rates can reach the WAV size limit earlier. Each session owns its project file. Use a separate project copy for parallel edits. Specify how return signals and tails appear in stems. Test alignment, cancellation, existing-file protection and plug-ins that cannot render offline. Bounce a selected range to a new editable audio region. Add freeze only once unfreeze can restore the editable chain, source, routing and lanes.

#### Multi-instance verification

Two headless workers rendered independent copies concurrently. Ten separate four-bar renders of the same nine-track project with two Serum2 instruments produced identical PCM in this test. Median request-to-completion time was 0.73 s for 7.06 s of audio. AU preset latency must stabilize before compensation is computed. A change during rendering fails the export. Results depend on the plug-in and preset.

Against `ea2de20`, 12 alternating pairs of the standard benchmarks showed no misses, with some noisy 500-block p99 results up to 9.6% slower. Six additional alternating pairs using 5,000 blocks per case in both builds gave the following median p99 times for 32 tracks and 61 sends. No deadlines were missed. Repeat under heavier concurrent workloads before setting a worker limit.

| Frames | Static before → after (µs) | 125 lanes before → after (µs) |
|---|---|---|
| 64 | 27.80 → 28.05 | 53.75 → 55.05 |
| 128 | 51.15 → 51.85 | 107.35 → 108.05 |
| 256 | 99.05 → 101.50 | 212.15 → 214.25 |

The 32-strip reload median across the 12 standard pairs went from 13.07 to 13.00 ms. Named desktop audio initialization and MIDI isolation passed. Physical MIDI, microphone input and subjective listening were outside this check.

## Recording checkpoint

Take lanes and comping are deferred. Existing recording workflows remain supported.

### MIDI takes

The MIDI portion of [#30](https://github.com/startup-engineer/relay/issues/30) shipped in four phases. [Routing](https://github.com/startup-engineer/relay/pull/81) separates arm from selection. [Rust capture](https://github.com/startup-engineer/relay/pull/82) records each physical event once at its render offset. [Placement](https://github.com/startup-engineer/relay/pull/83) validates every destination before publishing one undoable edit. The [desktop](README.md#record-midi) and [agent controls](CONTROL.md#midi-recording) share the take lifecycle.

A virtual CoreMIDI source drove Serum2 and a sampler simultaneously. Both clips preserved note timing, velocity and sustain through undo, redo, save, reopen and replay. The soloed instrument produced a nonzero master signal. Hardware keyboard feel and subjective audio quality remain unverified.

Loop recording uses a [continuous capture clock](https://github.com/startup-engineer/relay/pull/85), [atomic placement](https://github.com/startup-engineer/relay/pull/86) and [bounded preview](https://github.com/startup-engineer/relay/pull/87). Overdub layers passes. Replace keeps the last visit to each position. The transport + control and record-mode share one preference. The last chronological take remains available through record-take in memory.

A three-pass virtual CoreMIDI test with Serum2 and a sampler captured two attacks once each. Replace, undo, redo, save, reopen and replay passed with no reported MIDI drops or render overruns. The live sampler borrows voice state in place. Across six alternating offline runs against the pre-loop build, the 32-track full sampler workload at 128 frames moved from 28.81 to 24.50 µs p99. Neither build missed deadlines at 64, 128 or 256 frames. The separate 32-arm overdub benchmark also missed none.

Follow-up work includes persistent take lanes and comping, source and channel filtering, richer controller data, recording latency calibration and recovery across process interruption.

### Audio takes

[Recording](README.md#record-audio) uses an [off-thread WAV writer](https://github.com/startup-engineer/relay/pull/90), [atomic region placement](https://github.com/startup-engineer/relay/pull/91), [opt-in input and monitoring](https://github.com/startup-engineer/relay/pull/92) and the [shared recording controller](https://github.com/startup-engineer/relay/pull/93). Input tests cover denied permission, simulated loss, alignment, file collisions and writer failure. The device and routes reset on open.

Live resampling captured 105,472 frames at 44.1 kHz. After undo, redo, save and reopen, the soloed 38,912-frame loop matched both recorded channels exactly at quarter gain with no reported overruns. Across 12 alternating offline runs, full sampler p99 at 128 frames was 24.00 µs before and 24.11 µs after. All tested buffer sizes met their deadlines. The physical microphone remained off.

Long takes now use bounded disk streaming with the existing one-hour arrangement horizon. Remaining work includes physical input and loopback calibration, aggregate media budgets, persistent take lanes, mixed audio and MIDI takes and device drift correction. Keep the same atomic placement boundary for future modes.

## Work that can proceed in parallel

- Extend [resource management](docs/media-resources.md) from accounting to safe loader admission and include future freeze files.
- Continue [history coverage](https://github.com/startup-engineer/relay/issues/26) for native plug-in gestures and preset replacement. Protect intervening edits on replay.
- Extend automation target discovery and test safe parameter bindings. Use the take lifecycle for gesture recording once it is stable.
- Keep collaboration external. Build the typed client and optional MCP adapter over the existing API, followed by reversible audition, attributed batches and repeatable rehearsal. Keep chat and model credentials outside Relay.

## For each implementation PR

Run the shared regression suite, compare sparse and dense projects against the previous build, and verify desktop and agent edits against the same saved project. Keep allocation, file access and graph preparation off the callback. Record hardware and plug-in coverage separately from offline tests. Update this checkpoint and the roadmap when a milestone merges.
