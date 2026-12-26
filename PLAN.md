# Relay implementation plan

[Product roadmap](ROADMAP.md) · [Control API](CONTROL.md) · [Arrangement edit contract](docs/arrangement-edits.md)

## Checkpoint after audio recording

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

## Production priorities

### 1. Warp and stretch arrangement audio

- **Timing foundation.** The Rust [warp map](rust/src/warp.rs) pairs original file frames with clip-local ticks. Compile against the absolute placement to avoid drift. Read either direction for seeking and waveform geometry. This module is isolated from playback until the renderer and edit contract are ready.
- **First audible result.** Fit a known four-bar loop to the project tempo with pitch preserved. Compare candidate stretchers on drums, sustained chords and vocals. Measure transient displacement, pitch drift and stereo alignment, and listen for smearing. Check licensing before choosing a dependency. Preserve the existing unwarped path.
- **Editing and persistence.** Keep source references and anchors immutable across revisions. Rebuild derived audio off-thread on tempo or marker changes, reject stale results and publish atomically. Share the result across playback, waveform, bounce and export. Test seek, trims, splits, duplication, loops, undo and project reopen at different device rates.
- **Producer and agent controls.** Expose fit-to-bars, original tempo, warp enable and marker edits through the same revision-checked commands and editor. Test on resident and streamed media.

### 2. Advanced MIDI editing

Start with multi-note selection and velocity editing. Add quantize strength, swing, note-end handling and seeded timing and velocity variation. Preview from the original notes and commit each gesture as one undoable edit. Preserve note identities and test chords, overlaps, clip boundaries and UI/API parity.

### 3. Render mixes and stems, then freeze

For [#31](https://github.com/startup-engineer/relay/issues/31), render a selected range using the same automation, routing and delay compensation as playback. Specify how return signals and tails appear in stems. Test alignment, cancellation, existing-file protection and plug-ins that cannot render offline. Bounce a selected range to a new editable audio region. Add freeze only once unfreeze can restore the editable chain, source, routing and lanes.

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

- Start [resource management](docs/media-resources.md) with unique asset accounting. Include derived warp and freeze files when those land.
- Continue [history coverage](https://github.com/startup-engineer/relay/issues/26) for native plug-in gestures and preset replacement. Protect intervening edits on replay.
- Extend automation target discovery and test safe parameter bindings. Use the take lifecycle for gesture recording once it is stable.
- Keep collaboration external. Build the typed client and optional MCP adapter over the existing API, followed by reversible audition, attributed batches and repeatable rehearsal. Keep chat and model credentials outside Relay.

## For each implementation PR

Run the shared regression suite, compare sparse and dense projects against the previous build, and verify desktop and agent edits against the same saved project. Keep allocation, file access and graph preparation off the callback. Record hardware and plug-in coverage separately from offline tests. Update this checkpoint and the roadmap when a milestone merges.
