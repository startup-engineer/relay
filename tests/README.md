# Relay test bench

The control suite accelerates 123 seconds of resampling through the writer, splits at 121 seconds, checks undo and redo, reopens the project and compares a stereo transient. Region tests cover prefetch across a wrap, page edges and silent gaps. Sparse RF64 and waveform fixtures exercise large offsets without checking large media into Git.

Run from the checkout root. The offline engine tests create no audio device or MIDI connection. Keep local projects, recordings, benchmark binaries and raw measurements outside Git.

| Command | Coverage |
| --- | --- |
| `make test-core` | Deterministic tests without installed instruments |
| `make test` | Core suite plus isolated plugin probes and Serum2 save, restore and restart |
| `make build/benchmark` then `build/benchmark --streaming` | 32 independent readers on one synthetic WAV, 128 frames at 48 kHz. Checks transport progress and zero page misses. Timing excludes 500 µs of pacing per block. Shared OS file cache means this measures render cost and worker scheduling, not cold storage bandwidth. |
| `build/benchmark --resources` | Time control-thread resource snapshots during 32-lane rendering with 4,096 regions per lane and 1,024 independent media allocations. Counts queries over one 60 Hz frame budget and callback deadline misses. No AppKit drawing or IPC. |
| `make benchmark` | Offline sampler render timings |
| `build/benchmark --audio-recording` | Compare a full 32-track sampler graph with and without real worker-backed stereo recording. Temporary media is cancelled after each run. |
| `make build/benchmark` then `build/benchmark --recording` | Compare monitoring and recording 16 MIDI messages per block on 32 arms at 64, 128 and 256 frames. A separate overdub32 workload injects one pair every 32 blocks and checks repeated playback without duplicate capture or overload. Unmapped notes isolate capture and routing from sampler voices. |
| `make compare BASELINE=.local/benchmarks/before` | Alternating baseline and current measurements |
| `make compare BASELINE=.local/benchmarks/before PLUGINS="Serum2 BA-1"` | Installed AU instruments together, without notes or editors |
| `make build/sample-file-test` then `build/sample-file-test "/path/to/file.wav"` | Local stereo slice recall, boundary samples and silence |
| `make undefined-check`, `make address-check`, `make thread-check` | Optional sanitizer runs. Check that instrumentation actually starts. |

## Offline stretch comparisons

This optional macOS bench compares identical 48 kHz stereo sources and target
durations. It never opens a session. Keep binaries and audio local. The app
does not link to the reference engines. Use the following dependencies for
the reference run, with `pkg-config` resolving Rubber Band 4.0.0 and
libsndfile 1.2.2. Point the environment variables at existing local checkouts.

- [Signalsmith Stretch 1.3.2](https://github.com/Signalsmith-Audio/signalsmith-stretch/tree/88061fd4eda56a2353c5d65c74aa3f4ccf76f9da)
- [Signalsmith Linear 0.6.6](https://github.com/Signalsmith-Audio/linear/tree/7bb1c8f36794d6980080ce817c91f8da8fe56a66)

Supply three complete loops without lead-in or reverb tails outside the bar
boundaries. The reference inputs are 16 beats of drums at 134 BPM, 8 beats
of chords at 130 BPM and 32 beats of vocal at 134 BPM. The bench fits those
beat counts at 120 and 145 BPM regardless of filenames. Use a fresh directory.

```sh
mkdir -p .local
export SIGNALSMITH_STRETCH=/path/to/signalsmith-stretch
export SIGNALSMITH_LINEAR=/path/to/linear
tests/stretch-compare.sh .local/stretch-test drums.wav chords.wav vocal.wav
```

- Relay uses the shipping `Warp::prepare` worker with two endpoints, Beats
  on drums and Stretch on the other inputs. The vocal crosses the worker's
  eight-second window threshold. Rubber Band uses R3 offline, both passes,
  linked channels and no internal threading. Signalsmith uses `presetDefault`,
  seed 42, portable FFT and latency-compensated `exact`.
- `timing.csv` measures preparation from file decode through output waveform
  generation including any necessary buffer conversions. One warm-up produces
  the listening files. Six subsequent runs rotate execution order and report
  minimum, median, maximum and output seconds per wall second at the median.
  File export and analysis are outside the timed interval. Measure render
  callback load separately.
- `quality.csv` reports unnormalized stereo peak and RMS, a 440 Hz crossing
  estimate over the middle half of a sustained tone, and the mean absolute
  timing error of 16 isolated impulses. The energy column measures the share
  within ±2 ms of the detected peaks. These probes catch pitch shifts and
  attack smearing. Listen to music for phasing, consonants and groove.
- Output WAVs are floating point. Peaks can exceed 0 dBFS. Match loudness and
  allow headroom **before** playback or conversion to integer formats. Use
  the same start time to switch between engines, with no peak limiting or
  per-engine processing. The two probe WAVs are test inputs, not audition clips.

See the [matched listening bench](listen/README.md) for blind switching, looping and stereo comparison reels from the same renders.

## Before changing the renderer

Build the benchmark once on the original revision. Preserve that executable throughout the change.

```sh
make build/benchmark
mkdir -p .local/benchmarks
cp -n build/benchmark .local/benchmarks/before
```

After editing, run the tests and compare. Use a fresh name for each baseline. Compare only matching benchmark implementations on the same machine with similar power, display and background loads. Run the comparison in isolation from other test jobs. Each pair alternates execution order. The table summarizes four trials by taking the median of each metric and summing overrun counts. Raw trials go in timestamped CSV files under `.local/benchmarks`. Record the two revisions with results in the change description.

Each workload uses 48 kHz, 100 warm-up callbacks and 3,000 timed callbacks per buffer size. Timing includes the renderer and capture ring. The 32 sampler tracks use silent stereo data. Idle tracks do no playback, loops stream full samples, and mono, four and full use 1, 4 and 16 active voices per track. The sequencer case schedules 256 single-tick test notes per track outside the sampler key range. It checks that triggers advance and isolates event delivery from voice rendering. AU timings reflect idle patches. Offline timings exclude hardware scheduling. Investigate repeatable regressions and deadline overruns. Do not treat a single noisy timing as a correctness failure.

## Adding a regression

Reproduce a bug with the smallest deterministic fixture and assert observable output. Keep the failing case when the bug is fixed. Test boundaries on both sides of a buffer and include a negative case when rejecting input. Add new suites to `test-core` if they need no plugins or private assets.

- `sampler.cpp` checks slice boundaries, releases, choke, idle transitions and block-size equivalence.
- `clip.cpp`, `midi.cpp` and `concurrency.cpp` cover timing, event ownership, publication and recovery.
- `engine.mm` covers the integrated offline graph, loading, revision conflicts, transport, timing counters and silent capture. `engine.py` creates its temporary fixture.
- `project.mm` covers document validation and mixer behavior. `check.py` probes local plugins in an isolated temporary session.

For live acceptance, compare the same saved project, selected track, visible editors and display rate. Inspect the DSP indicator and `./relay status` during playback. Verify moving playheads, preview while looping, keyboard input and audible tails separately. Keep the hardware, plugin and listening limits in the report.

### Timeline and sampler display

Run `make test` for stereo range queries against brute-force PCM, viewport geometry, timeline repeats, pitch fitting and meter behavior. Waveform summaries are built during sample preparation. They are never calculated on the audio callback.

For a desktop check, open a stereo sample with different left and right transients. Check Full, Slice and Attack, pan between cuts and return to Full. Verify that markers line up after zoom, a split and undo. Moving display gain should leave audio levels unchanged. Check the clip shading and vertical seams through trailing silence, repeats and free panning across eight-bar tile boundaries. Enable the full loop alongside sequenced chops and check that both remain visible. Check mute, solo and meter decay. Repeat on standard and Retina displays when available. Offline tests cannot verify AppKit drawing, physical MIDI or audible plug-in playback.

Desktop regression checks for shutdown and the track viewport

- In a test session with a real AU instrument, save while playing, quit with the instrument loaded, check for a new crash report, then reopen. The engine teardown test checks track release and repeated shutdown. It cannot exercise a vendor's process exit handlers.
- With no notes and Loop off, verify a single labeled source preview. Mute changes must preserve it. Enable the loop and verify timed clips replace the preview. Check horizontal momentum over the lanes leaves the track names aligned with the ruler, including with always-visible macOS scroll bars. Check vertical scrolling with more than four tracks.

### Timeline redraws during playback

Build with `make build/lane-redraw` and run `build/lane-redraw "/path/to/a.relayproject"` with a trusted local sampler project at 44.1 kHz. Use the same test source on both revisions. Older harnesses bypassed region staging and may have measured a source preview instead of arranged clips.

* Project read includes parsing and validation. Decode includes PCM conversion and building waveform indexes. The harness removes plug-in tracks before graph staging, so it never instantiates an AU. Use sampler-only fixtures to preserve solo and mute relationships.
* Cold pages include process-first AppKit and font initialization. Pages @2x repeats the same offscreen preparation with warm frameworks and fresh images. Install measures graph publication into an empty engine, excluding live device handoff and UI attachment.
* First draw at 1× builds tiles and composites them into a bitmap. Cached p95 covers 120 subsequent repaints. Uncached raster bypasses the tile cache and draws directly into the bitmap 11 times, reporting the median.
* These are separate measurements. Do not add them to estimate time to first display. The CLI polls replies every 20 ms and `./relay wait` sleeps another 100 ms between pending responses. Measure wall time, UI frame gaps, plug-in work and overruns separately in a live test.

The engine regression test checks pixel reuse and invalidation on page, mute and edit changes.
`build/waveform-test` compares indexed and raw extrema against a scalar reference
and exercises short tails, unaligned stereo cuts and missing values in a
reduction lane. For changes to the shared peak scanner, compare both decode
(index construction) and uncached raster (partial-block queries) with
`tests/compare_ui.py`. Report cold pages separately because first-use font
setup can dominate the process-first run.

For live validation, start playback with four tracks fitting the viewport and check that scrolling cannot bounce the list. On a taller project scroll through multiple rows. Check that meters continue updating, time stays aligned with the ruler, and the sampler retains its independent zoom.

### Click and playhead regressions

On a Mac with a window server, run `make build/desktop-clicks && build/desktop-clicks`. An offscreen window dispatches play, pause, stop, track, loop, mute and solo actions with silent fixtures. It verifies that transport actions preserve the view hierarchy, scroll offset and zoom. Timing covers target handlers only. It excludes physical mouse tracking, display composition and hardware audio.

For live checks, compare `./relay status` before and after interacting. `timelineGapsOver50ms` counts visible timeline display callbacks separated by more than 50 ms. `lastTimelineGapMs` gives the most recent such interval. Window transitions and modal dialogs can also affect these counters. Check audio overruns independently.

### Transport mode and frame publication

The control thread owns the requested mode and rewind generation. The callback publishes frames for that generation. A pending rewind reports frame zero until the callback publishes the new generation. The UI and local commands use the same transport actions. Read `transportMode` in status for stopped, paused or playing, including paused at frame zero. Pause while stopped leaves the transport stopped. A changed tempo stops and rewinds.

The engine test covers requests issued between callbacks. The desktop click test forces a button refresh in the interval after Stop but before the callback, then tests immediate replay, repeated clicks, tempo changes, sampler loop activation and commands sent through the local control handler. Exactly one transport key must be selected.

`make test` includes `build/paint-test`. It draws dense alternating stereo extrema
into Retina bitmap contexts at lane and sampler sizes, checks independent channel
coverage, and times geometry plus rasterization. Compare on the same machine.
The desktop handler benchmark excludes drawing. For live checks compare the
change in timelineGapsOver50ms and audio overruns separately during playback,
Loop off/on, scrolling, track selection, and a timeline page turn.

### Launch and project load

Use the packaged app from `make app` so the signed Relay Chooser is present.
Save edits first. Check `./relay status` after launch, chooser cancellation,
first open and repeat open. `loadMs` separates window construction, worker
device setup (including output start), plug-in discovery, document validation,
sample decoding, first-page drawing, installation and view refresh.
`refreshToDisplay` measures the next display callback after project refresh.
`refreshToFirstLanePaint` measures elapsed time from the most recent track-list
refresh through the first completed lane draw, or zero until a lane draws.
Neither measures physical scanout. Worker timings may overlap.

For the interval from completed project refresh to the next display callback,
inspect these additional `loadMs` fields in milliseconds. When that callback
ends a visible gap over 50 ms, the matching `recentTimelineGaps` entry retains
its own `loadMs` snapshot even after the next open.

- `refreshToDisplayMainCPU` counts main-thread CPU time across the interval.
- `refreshToFirstWait` is elapsed time until the main run loop first prepares
  to wait. Zero means no wait observed.
- `refreshToDisplayRunLoopWait` sums completed before-wait / after-wake
  intervals in common modes. It includes wake-up scheduling latency.

Read the completed interval once `refreshToDisplay` is positive. High CPU
suggests profiling main-thread work. An early wait followed by long waits and
low CPU points toward callback delivery or display cadence. Low CPU and little
observed waiting may indicate blocking or descheduling elsewhere. These
signals overlap and cannot identify a specific blocking call or GPU delay.
Compare with `stageMs`, which spans the entire gap including pre-refresh work.

Compare `./relay status` before and after a cold sampler-only open, a warm
reload, then the same operations with one AU. Compare `uiStages` count and
totalMs deltas for each step. Record `workerStages` before the next import
replaces it. With one soloed AU and several sampler tracks, verify AU creation
and restore appear on the worker, and check the main-thread lane paint cost
against a sampler-only reload. Compare three alternating opens of each project
and three consecutive sampler reloads with the same window and display scale.
Report intervals above 50 ms separately from command round-trip time, which
includes worker preparation and polling. Include a separate snapshot, restore, detailed
track query and editor open. Check `recentTimelineGaps` for matching
`stageMs` entries. A preceding event alone does not identify the cause.
Monitor audio overruns separately. The engine tests use synthetic timestamps
and offscreen lane draws, so real plug-in timings require a live session.

The engine tests cover exclusive graph publication, bounded silence during a
handoff, stale loads, failed decoding and first-page eligibility. Desktop tests
also check preservation of dirty sessions and changed selections. Test actual
hardware startup, file authorization dialogs and third-party AU startup manually.

To compare UI revisions, run `make build/desktop-clicks build/paint-test build/lane-redraw`
on each version. Copy the baseline binaries into a separate directory before
rebuilding. Run `python3 tests/compare_ui.py BASELINE_DIRECTORY --project PATH`
to alternate five pairs of trials. Omit the project for synthetic fixtures only.
The summary reports medians of each trial's statistic, including its worst
scroll step. Use the same machine and project for both builds.

For startup comparisons, build both revisions with the same test harness.
The cold-window timing measures construction of an offscreen eight-track
window after AppKit setup. It excludes device discovery and time to display.
Older harnesses omit this metric. Cold pages capture the first raster in a
separate process **without** a window, including first-use text layout. Both
timings include the first Plex font access, so do not add them together.
Compare repeat pages, uncached raster and scroll steps separately to catch
a startup improvement that makes subsequent drawing more expensive.

Run `make test-coremidi` on a Mac with CoreMIDI access and fewer than 64 connected sources. Keep other devices connected during the test. It adds and removes a temporary silent MIDI source twice, without opening an audio host.

### Agent navigation

Run `make test-desktop` for offscreen UI checks. They drive the
same dispatcher and window as the desktop, including deterministic display times,
manual interruption, cancellation receipts, visual-only fader offsets and stale
revisions. The CLI fixture checks serialization without acquiring the live host.
For a live sampler session, record the selected ID, revision, transport mode,
render overruns and timeline gaps. Try a combined reveal and zoom in both
directions, interrupt one gesture, inspect the sampler and return to Fit.
Check that playback continues, selection and revision stay fixed and the number
of long frames does not increase. Measure live AU editor creation separately.

## Instrument history across instance replacement

Build with `make build/live-control`. To exercise a locally installed AUv2 instrument,
run `RELAY_TEST_AU=Serum2 ./build/live-control` or substitute the component basename.
Use a test instrument whose first writable parameter can change to the other end
of its range. The test uses a fresh instance in a temporary session without opening
an editor, starting a second host or connecting to audio hardware. It changes one
parameter, removes the instrument, waits for asynchronous undo, and checks exact
parameter replay on the replacement instance. It measures state, not audible output.
The normal suite does not require third-party instruments.
