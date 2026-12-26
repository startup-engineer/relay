# Relay engine in Rust

This independent library implements Relay's project model, 960 PPQ beat clock, transport requests, callback advancement, presentation-time interpolation, clip validation, per-track scheduling, sampler voices and multitrack mixing. The core library forbids unsafe code. The desktop integration uses the separate live, live-midi and live-au crates to isolate native calls.

## Project core

Each desktop `RelayProject` owns one [Rust document](src/project.rs). It holds tempo, selection by stable ID, ordered tracks, mix settings, normalized sampler cuts, mapping, loop and choke flags, and editable clips. The loader builds a separate document before handing it to the main thread. The audio callback never accesses the document.

Desktop and agent edits pass through the same engine methods. Foundation checks property-list types and bounds before passing typed values through [the bridge](live/src/project.rs). Rust copies the inputs and accepts or rejects the entire row. After acceptance the host publishes the same immutable values to AppKit and updates the relevant render controls. Edits that omit the clip reuse its validated notes. Explicitly clearing a clip removes it. The host retains file encoding, opaque AU data, revision tokens and asynchronous operations. Saving captures current AU state in a detached snapshot.

Run `make test-all RELAY_NO_HOST=1` to test the core and desktop bridge without starting a second host. Set `RELAY_TEST_PROJECT` to an absolute path to a trusted sampler-only project for an additional document round trip and the separate offline render comparison. The document tests also cover legacy defaults, opaque plug-in data and dense-track edit timing. These tests do not instantiate the saved plug-in or measure UI frame rate.

## Transport and sequencer

The desktop uses the same [transport](src/transport.rs) and [scheduler](src/clip.rs) as offline sessions. The UI owns a controller, and the audio thread owns a render cursor. Playback mode, tempo and rewind generation travel together. The playhead reads a bounded snapshot of the render cursor’s presentation time. Project tempo is persisted separately.

Each track owns a control-side clip publisher and a render-side player. For a lane edit, `Project::replace_prepared` returns the compiled schedule from validation. A cleared pattern publishes silence. The host stages the schedules for a batch before publishing any of them and retires superseded storage outside the render gate. Settings edits keep the existing schedule. The player claims the latest complete edit at block start and retains its position between live MIDI events. Scheduled events at a given sample are delivered before keyboard input at that sample. The host routes them to the sampler or AU synchronously. No callback pointer is retained. Both endpoints are allocated before publication and destroyed after the graph has retired them.

## Live graph and track lifetime

The default desktop uses an [ordered Rust graph](src/graph.rs) of at most 32 sources feeding one stereo master. Each node owns a stable host track handle. The [live adapter](live/src/graph.rs) borrows the published prefix once per block, asks the host to deliver MIDI and render each device, then applies solo routing, gain, pan, metering and master limiting. Muted and excluded sources still advance. A silent or failed source contributes no samples. The host lends one pair of reusable scratch planes.

The control thread prepares a complete track before appending it. A concurrent callback can finish its original prefix. Moving and removing tracks and swapping whole projects require exclusive access through the host render barrier. A replacement graph is staged separately, so preparation failures discard only the incomplete graph. Removal hands the track back to the control thread for disposal after the barrier. Destroying a retired graph releases its remaining handles there too. No callback owns destruction or waits for an edit.

The scheduler reuses the next edge only after a contiguous drain at the same clock rate. Publication, rewind, pause, panic and discontinuities invalidate that shortcut.

## Desktop integration

From the repository root with Cargo and rustc available, run `make test-live`. This links the actual desktop code against Rust for project edits, transport, sequencing, sampler rendering, stereo mixing and limiting, MIDI ingestion and timing, and AUv2 MIDI delivery and rendering. It runs client, mixer, MIDI, concurrency, sampler and mocked AU checks without opening devices. Use `make test-desktop` for the offscreen UI. The optional `make test-live-au` uses the installed Apple sampler offline. Compare revisions with `make compare BASELINE=path/to/saved/benchmark`.

When Relay is closed, `make app` packages the Rust backend in the usual app. The build uses Cargo on PATH or the local rustup installation in `rust/.toolchain` when available. A missing Rust toolchain fails the default build. Standalone AU probe and offline commands use the same executable as the application. Each uses the same checkout and host lock. Check the `backend` field of `./relay status` after launch. Never launch a second host. No restart or app replacement is required for offline tests.

The shared Objective-C++ host owns Core Audio and Core MIDI device setup, AU discovery, state, editor windows, device preparation and teardown, render exclusion, live note and pedal routing, file decoding and the UI. The Rust render path borrows PCM only during each callback. Persistent voices, events and scratch space are owned by a per-track handle prepared before publication and freed on retirement. Plug-ins still execute in process and can stall or crash it. Before primary use, verify real keyboard timing, sustain and panic, device deadlines, switching while playing, capture and plug-in editor save/recall on hardware.

Create the controller and render cursor together during setup. Move the cursor to the render thread and keep the controller on the control thread. The requested mode distinguishes stopped, playing and paused even at frame zero. Stop and tempo changes immediately report frame zero until the audio thread publishes the matching rewind. A stop followed by play before the next callback still rewinds. Playing callbacks publish presentation timing with atomic stores. Pause preserves the final presentation timestamp until queued frames drain. Resume bounds the display at the start of the new run. Only the reader retries. Keep both endpoints alive until output has stopped so final deallocation occurs off the callback.

Audition loops use half-open device-frame ranges. `set_loop(start, end)` arms a loop without moving. `play_loop(start, end)` publishes the range, start position and playing mode together. Invalid requests leave the previous state intact. The 4,096-frame minimum bounds an 8,192-frame callback to three spans. Seeking before the range plays the lead-in. Seeking at or beyond its end plays freely. Stop rewinds and retains the range. `clear_loop()` continues from the current cursor. The desktop clears the range on project replacement. Loop settings are transient.

Use `RenderCursor::plan` and `begin_plan` for looping playback. The device timestamp, live MIDI dispatch, AU render and metering stay callback-wide. Source reads follow the plan. The sequencer releases held notes before retriggering at each wrap, using offsets relative to the original callback. Live keyboard hits continue. As on seek, notes that began before the loop start are not reconstructed. The transport clock does not add a crossfade at the cut. Check the sound of loop boundaries and third-party AU release tails on hardware.

Compile clips on the control thread. Each placement has up to 256 notes. The lane owns a dynamically sized array of sorted events. Create a publisher and a player with `clip_channel` before starting output. Move the player to the render thread and publish compiled clips from the control thread. Each callback begins a schedule and drains it up to successive exclusive offsets to interleave live input. The handoff uses three preallocated slots and an atomic index exchange. Each endpoint owns one slot. Rapid edits replace the pending slot until the player claims it at block start. An unchanged callback performs one atomic check. An updated callback exchanges ownership of the entire schedule in constant time. The producer reclaims retired schedules. The internal exchange crate isolates the unsafe slot access behind single-writer and single-reader endpoints. There are no callback locks, retries or allocations. The event sink must also be safe for real-time use.

## Sampler

Prepare a `SliceMap` from normalized boundaries or equal divisions before playback. Each of the 1–32 regions needs a distinct MIDI key and at least one source frame. The sampler borrows decoded stereo frames, so the source stays valid for its lifetime. It mixes up to 16 voices into caller-provided frames. Choke releases older voices. Live hits play to their end while sequenced voices follow their gates.

Dispatch up to 6,144 events per block in offset order. Invalid batches return an error before any mutation. The caller owns event merging and overflow recovery. The render path uses fixed voice storage and performs no heap allocation. Loading files, updating maps across threads and preview requests are outside this milestone.

Use `render_track` to fill a track buffer with a full-file loop or silence before adding live and scheduled hits. Full loops follow the absolute transport frame, so enabling a loop mid-session aligns with other tracks. Pausing freezes the loop and lets live voices continue. Rewind clears old voices before dispatching new hits. Use `render` for additive hits only.

## Offline stereo mixer

Construct `mixer::Mixer` once before rendering. Each call to `render` takes one transport block, up to 32 sampler tracks, a matching list of ordered event slices, and up to 8,192 caller-owned stereo output frames. Preflight rejects invalid batches before touching track state or output. Tracks share one reusable scratch buffer. Muted tracks still advance their voices.

The mixer applies linear stereo balance, gain, mute and solo in track order. It exposes each channel's latest peak and the maximum left and right levels since the last drain. The returned master peak is measured before clamping output to ±1. The local peak history and optional display meters drain independently.

Use `Track::metered` or `Mixer::metered` at setup to get a separate `Meter` for the UI thread. Each render writer publishes the stereo maxima as one atomic word. A display drain consumes both channels together. The writer uses one comparison and at most one fallback store if the reader drains concurrently. Master peaks are measured before clipping. Retire the mixer and tracks off the render thread after playback stops.

## Integrated offline session

Create a `Session` with the device rate and a mixer, add prepared sampler tracks and clips before rendering, and keep the returned transport controller and clip publishers. Each `render` call advances one shared block and merges scheduled edges ahead of equal-offset live events. Supply one offset-sorted slice per track, including empty slices. This direct path expects already routed events, with a maximum of 2,048 per track per block. A minimum 8 kHz rate bounds scheduler work even at 300 BPM. During setup, call `session.take_controller(index)` once per remotely controlled track. This transfers sole control of gain, pan, mute, solo, full loop and choke to that writer. Modify a copy of `requested()` and publish the complete state. Invalid values leave the previous request intact. Each valid block checks for updates before computing solo and mixing. An interrupted writer delays that track's edit until a later block. Rendering never retries, and unrelated tracks can update independently. A request is per track, so multi-track changes are not atomic together.

The session claims pending clip edits before mixing any tracks. Each lane owns its player and sampler together. Inspect a track through `session.track(index)`. A single 4,096-hit buffer is reused across lanes after each has mixed. This reserves 48 KiB for merged hits at the current hit size, regardless of track count.

Run `cargo run --offline --release --example session_cost` to time 1,000 blocks at three event loads with 32 sampler tracks and 128 frames. It measures the offline session with silent data and empty clips. It excludes external devices and plug-ins.

Device routing, hot-swapping tracks and plug-in execution are outside this offline layer.

## MIDI routing for sampler sessions

Use `Session::render_midi` for channel messages instead of the direct `render` path. Capture `session.destination(index)` at receipt. Destinations are scoped to a session, so tokens from an old graph cannot trigger the same slot in a new graph. The caller supplies sorted, block-relative frame offsets. For host timestamps, create a scheduler with `session.midi_scheduler(numerator, denominator)` using the host nanoseconds-per-tick ratio. Supply timestamped MIDI 1.0 UMP words through `push`, then use `render_scheduled` with the presentation timestamp and current host tick. Zero packet timestamps use the receipt tick. The scheduler maps the previous input interval to the block, retains its lead through ordinary callback jitter and reanchors after a discontinuity. Late messages land at frame zero, ties preserve receipt order and boundary messages wait for the next block. Future messages count against the same 2,048-message limit.

The scheduler has one owner. Recreate it with each session or device-rate change. A cross-thread producer queue and Core MIDI callback adapter remain separate integration work.

A note-off or zero-velocity note-on pairs with the oldest press matching source, channel and key, including unarmed presses. Releasing a live sampler key preserves one-shot tails. CC 120 and 123 stop affected sampler voices. Sustain and sostenuto have no effect on these one-shots. This layer does not implement instrument pedal routing.

A block accepts 2,048 total messages from up to 64 sources and tracks 512 held presses. Malformed input or overflow discards the block's live hits, clears held ownership, stops sampler voices, and suppresses sequenced onsets for that block. Full loops continue. An explicit panic requests the same recovery. `midi_stats()` exposes matched on/off counts, held presses, unmatched releases, drops and resets. All routing is offline and uses preallocated storage.

## Verification

Run `cargo test --offline` and `cargo test --offline --release` here with stable Rust and a C++17 compiler. No external crates are required. For the optional project-local toolchain, run the following in this directory first.

```sh
export CARGO_HOME="$PWD/.toolchain/cargo" RUSTUP_HOME="$PWD/.toolchain/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
```

The integration probes link the shipping Rust library through the C++ bridge. These comparisons check marshalling and host integration against direct Rust calls. They share the DSP implementation. Independent sampler window sums and energies are pinned in `tests/sampler_parity.py`. The timing test compares 1,024 successive callbacks and 288 tick boundary observations across four sample rates and four tempos. It also compares 72 scheduled events using the fixture in `tests/clip.cpp`. Additional cases cover pause, panic, rewind, disabled and replaced clips, invalid input, capacity, exact callback boundaries and same-tempo edits. The publication tests exercise 20,000 concurrent reads and writes, writer preemption, skipped edits and release ordering. They cannot prove all possible thread interleavings.

The sampler test reuses the arithmetic fixture from the native sampler tests. Across 1,024 stereo frames it compares both output channels within 0.00001 and checks voice counts, masks, cursor and idle state against C++. On macOS, an Objective-C++ test also compares the native loop reader over 12 blocks including repeated wraps, pause, resume, disabled playback and rewinds. A second native test compares 32 channels across eight blocks of mixer changes including stereo peak drains and clipped output. The macOS session test compiles the native in-memory mixer with the checkout’s control sources and compares 8,362 stereo frames across 11 callbacks without starting the desktop app. The meter stress test exercises 100,000 writes and drains and checks stereo coherence. The harness never opens a device or writes audio.

Run `cargo run --offline --release --example publication_cost` to time the start of 10,000 callbacks with and without full-capacity updates. This measures the reader and initial scheduling only. It excludes publication on the control thread, thread contention, device I/O, plug-in work and event dispatch.

Measure concurrent project edits under real device load before release. Preserve a separate plug-in isolation plan because native plug-ins can terminate their process.

## Read-only project comparison on macOS

For a trusted local project containing only sampler tracks, run this from the crate directory with the Command Line Tools installed.

```sh
RELAY_TEST_PROJECT="/absolute/path/to/session.relayproject" cargo test --offline --locked --release --test project -- --ignored --nocapture
```

The opt-in test uses Relay's existing project reader and sample decoder at 44.1 kHz. It rejects instrument tracks before loading any plug-ins. Prepared PCM, normalized cuts, clip and mixer settings and the desktop mix pass through a private pipe. Rust builds a separate session and checks both channels of every frame plus each block's pre-clamp peak within 0.00001. The test runs 512-frame blocks through the first wrap of the longest source. It keeps decoded samples and both runs’ test data in memory, so larger projects require extra RAM. Nothing is played, exported or saved to the project.

From the checkout root, pass the project via `RELAY_TEST_PROJECT` to `make test RELAY_NO_HOST=1`. The desktop probe runs without opening devices. The comparison does not measure hardware latency, exercise plug-in hosting or live edits, or independently validate the shared decoder.
