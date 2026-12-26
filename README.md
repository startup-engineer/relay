# Relay

See the [product roadmap](ROADMAP.md) for milestones, dependencies and open work.

Press **A** to edit [arrangement automation](docs/automation.md), or right-click a mixer control and choose **Show Automation**.

Local macOS audio host for a producer and a programmatic collaborator. The desktop combines a Rust project core, transport, sequencer and audio backend with an Objective-C++ macOS host, Audio Units v2, Core Audio, Core MIDI and a local JSON control client. Requires Xcode command-line tools, stable Rust with Cargo, Python 3 and the plug-ins used by your projects. Audio input is opt-in. No hosted service, bundled plug-ins or network listener.

New agents can start with the [read-only session check](CONTROL.md#first-session-for-an-external-agent). See the [complete desktop CLI and JSON interface](CONTROL.md) for project, track, mixer, sampler and async commands. Run `./relay commands` against a compatible desktop build. Set [`RELAY_CLIENT`](CONTROL.md#external-control-attribution) to label external actions in Diagnostics and inspect the latest with `./relay control-state`.

Rust is the only engine. The desktop bundle and CLI host commands use the same executable, `build/live-relay`. Benchmarks and host tests link the same Rust library. Use `make test RELAY_NO_HOST=1` while a session is active. The [Rust desktop notes](rust/README.md#desktop-integration) describe which pieces run in each language and what still needs hardware testing.

Use **⌘Z** and **⇧⌘Z** for [project undo and redo](CONTROL.md#arrangement-history), including track creation and removal, tempo and agent parameter changes. Restoring an instrument loads a fresh instance in the background. Keep the session open to retain its history. Changes made inside the native plug-in editor do not create undo steps.

## Create tracks

Use **Create**, right-click the empty space below the tracks or use the buttons in an empty project. **⌘T** creates an audio track, **⇧⌘T** creates a MIDI track and **⌥⌘T** creates a return. **Add Instrument…** opens an AU chooser. **Add Sample…** loads a file into a sampler.

An empty MIDI track can record and edit notes without a device. It is silent. To hear an AU, create an instrument track. Assigning an AU to an existing empty MIDI track is not supported yet. Projects containing empty MIDI tracks require format version 10.

## Edit with the keyboard

Click a track title, audio region, MIDI clip or piano-roll note. **Edit** names the active target. **Backspace** and **Forward Delete** remove it. Deleting a track requires title focus and confirmation. Selecting a track for playback alone never targets it for deletion. Use **⌘Z** to undo.

- **⌘D** duplicates a selected clip or time range. **⌘R** renames a track or clip.
- With a track title in focus, **0** toggles mute, **S** solo and **C** record arm. **⌘↑** and **⌘↓** move the track.
- **+** and **−** zoom, **W** fits the arrangement, **Z** zooms to the selected clip or time range and **X** restores the view from before **Z**. **⇧⌥F** toggles playhead following. These commands are also in **View**.
- In **View**, **⌘1** narrows and **⌘2** widens the arrangement grid from 1/128 to 16 bars. **⌘3** toggles triplets, **⌘4** toggles snap and **⌘5** toggles adaptive spacing with zoom. Narrowing or widening returns to fixed spacing. The default is a fixed sixteenth. Hold **Command** for free timing during a drag. The piano roll keeps its own grid.
- Text fields retain their editing keys. These commands leave plug-in windows in control of their own keys.

## Record audio

1. Press **⌘T** or choose **Create → Insert Audio Track**. Click **In** on its strip or right-click the track name and open **Audio Input**.
2. Choose **External Stereo**, **Input 1** or **Input 2**. With headphones connected, choose **Enable Audio Input** and allow macOS microphone access. The Mac’s default input and output must have the same sample rate. To capture the stereo mix instead, choose **Resampling** (Σ). This works with the microphone disabled.
3. Choose **Monitor Auto** to listen while armed, **In** to listen continuously, or **Off** for hardware monitoring. Arm the track. Command-click additional audio arms to record together.
4. Set the playhead, or select a time range and press **⌘L** for a loop. Press **F9** to record. Press it again to finish while playing, or stop transport. After finalization the waveform is an editable region. **⌘Z** undoes the entire take.

Audio replaces only the interval covered. The most recent pass at each point wins and earlier passes remain in the underlying WAV. Linear takes can run to the one-hour arrangement boundary. Loop takes can capture up to an hour across passes. Short region files stay in RAM. Longer files stream from disk. Use an audio lane to place a long file, or **+ Sample** for a playable instrument. Record audio and MIDI separately. Files stay beside a saved project in its Media/Recorded folder or in **~/Music/Relay/Recorded** for unsaved projects. Keep the media when moving the project. See [recording controls and recovery](CONTROL.md#audio-recording).

## Record MIDI

1. Add an instrument or sampler. Click the round **Arm** control beside Solo. Command-click additional arms to layer tracks. Arming selects the track. Selecting another track leaves the armed inputs alone.
2. For a loop, select a time range and press **⌘L**. Recording uses those boundaries on every armed track. A cursor inside the loop starts a partial first pass. A cursor outside starts at the left edge.
3. Turn on **+** beside Record for **MIDI Arrangement Overdub**. You'll hear existing MIDI and earlier passes as you layer notes. Leave **+** off for **Replace**. Replace silences the armed sequence during recording and writes the last visit to each point, including rests. An entirely empty performance changes nothing.
4. Press **F9** or click Record to start or join playback. The header shows the mode, pass and number of attacks. Press **F9** again to finish and keep playing, or pause or stop. Double-click the resulting clip to edit. Undo reverses one complete take across tracks.

Recording into a repeated MIDI placement separates its passes into independent clips so only the recorded interval changes. If placement fails, pause, move the playhead to free space and choose **At cursor** to lay out all passes in order. **Retry** uses the original position. **Discard** requires confirmation. Resolve the take before saving or closing.

Sustain extends recorded notes. Pitch bends, controller lanes and persistent take lanes remain future work. The [control API](CONTROL.md#midi-recording) can read the last committed performance pass by pass until another take replaces it or the project closes.

## Desktop appearance

Relay bundles IBM Plex Mono Medium and SemiBold under the [SIL Open Font License](Resources/Fonts/OFL.txt). The desktop starts with the Mac appearance. Use the sun or moon to switch and remember a preference. Select **Sampler** or **Sequencer** to open the detail view. Drag Pan horizontally from −50 to +50 or double-click to center it. The control API keeps its normalized −1 to +1 range.

Right-click a track name, audio region or sequencer clip for the palette, a custom hex value or reset. Adjacent clips touch. Clip names truncate with an ellipsis as space narrows. A thin line marks edits, and empty space represents a real gap. Track and clip colors travel with the project. The sampler stays neutral. Choose **Edit → Undo Project Edit** (⌘Z) or **Redo Project Edit** (⇧⌘Z) for audio regions, MIDI clips, colors, mixing, sampler settings, tempo and adding, removing, renaming or reordering tracks. The desktop and control API share [32 steps of arrangement history](CONTROL.md#arrangement-history).

## Local macOS signing

For a development Mac, run `make local-signing` once before `make app`. This explicit setup creates or reuses a self-signed code-signing certificate named Relay Local Development in the login Keychain. Only the certificate fingerprint goes into the ignored `.local/signing-identity` file. The private key is imported as non-exportable for use by codesign. No system trust settings are changed. This key is for local development only.

The app and its chooser are signed together. macOS may ask for Documents access on the first signed build. Keep the identity across rebuilds. Run `make test-signing` to verify that two different builds satisfy the same signing requirements without launching them. A configured signing failure stops packaging before replacing the installed app. Fresh checkouts default to ad hoc signing until configured. Run setup again in a fresh checkout to reuse the existing key.

## Relay desktop

Double-click Relay.app in the checkout. Keep the bundle here so the local control client and app share .local/session. Pin the app to the Dock for quick access. Developers can build it with `make app` after closing Relay. The default app and CLI share one host lock. For parallel projects, see [named sessions](CONTROL.md#named-sessions).

- Choose an installed AUv2 instrument and click **+ Instrument**. Open its editor from the track. Armed tracks monitor all connected MIDI sources. With no tracks armed, selecting an instrument or sampler routes MIDI to that instrument or its chops for audition. Panic releases notes and resets sustain. The counters show received note-on and note-off totals, including velocity-zero releases. Panic does not reset totals.
- **+ Sample** loads up to two minutes of WAV, AIFF or CAF audio per track into memory. Click **Source off** to enable one pass of the full sample from arrangement zero and start transport. The source plays at its recorded speed, then falls silent. Use the transport loop brace for repeated listening. Keyboard triggering works independently.
- Up to 32 tracks share a stereo output. Each has level, pan, mute and solo. The stereo Master meter shows the loudest pre-clamp sample per channel between updates and turns red at full scale. Keep levels low. Desktop capture writes the mixed output.
- Press **Space** in the main window to play or pause. Press **Shift+Space** to resume from pause without changing the selected clip start. Holding Space toggles once. Text editing keeps normal keyboard input.
- The **File** menu contains New (⌘N), Open (⌘O), Save (⌘S) and Save As (⇧⌘S).
- **Save** writes a local .relayproject with track identities, selected track, mixer settings, AU state and sample paths. Use **Save As** for versions. Reopen from **Open**. Keep the original samples in place. Playback resumes paused. Only open trusted projects and plug-ins. Save often, especially after manual editor changes, which may not update the dirty flag. Relay prompts before replacing or closing a session with edits, a changed selection, unsaved tracks or an AU. An unchanged saved sampler project closes without a prompt. Relay does not autosave.
- Agent commands include `./relay tracks`, `./relay select TRACK_ID` and `./relay panic`. Parameter commands act on the selected instrument. Check selection before edits and save a named snapshot first. Desktop snapshot names are scoped to track IDs and accept up to 14 alphanumeric characters. Project open and save are in the UI.

Desktop validation included launch at 44.1 kHz with three MIDI sources, saving and reopening a Serum2 and XO project, and reading Serum parameters. The test suite checks mixer arithmetic, synthetic MIDI event handling, decoding a silent test fixture and saving and reopening sample references. Audible output, sustain behavior across controllers, and full state restoration for other plug-ins require hardware testing. The legacy CLI notes below apply to single-instrument sessions.

## Track controls

The left track header holds gain in dB, pan, mute, solo and vertical stereo peak meters. Drag a value horizontally or vertically. Hold Shift for fine adjustment. Double-click to restore unity gain, center pan or disconnect a send. A drag is one undo step.

Right-click a track name and use **Sends → New Return Track…**. The destination name appears above its send column. Drag the dash to connect a send. Use **›** to cycle through pairs when there are more than two returns. A return cannot send to itself. The **Sends** menu also offers exact percentages. **↻** toggles an unarranged sampler loop and **AU** opens the instrument editor.

## Device inspector

Select a track and click **FX**, or choose **View → Devices** (⇧⌘D). **+ Audio Effect** lists installed AUv2 effects. Relay tries the selected effect in stereo before adding it to the chain. **Bypass** preserves its position. The arrows move it earlier or later, and **Editor** opens the plug-in controls. Use **Remove** to delete an effect and **⌘Z** to restore it. The [control interface](CONTROL.md#stereo-insert-effects) uses the same edit path.

## Timeline and sequencer

Drag a window edge or use the green window control to enlarge the workspace. The minimum content size is 992 × 543 points. The mixer stays pinned as the timeline and editors expand. The timeline starts at eight bars. **Fit** shows the authored arrangement. **−** and **+** zoom around the center. Pinch, Option-scroll, or drag down on the ruler to zoom into a particular time. Drag up to zoom out. The closest view spans one beat. Scroll horizontally over the tracks or drag the ruler to pan freely. Shift-scroll works with a mouse wheel. Select a clip to make Play and Space start at the start of the selected clip, including after Pause or Stop. Selection alone leaves the current position and playback uninterrupted. Clicking a gap sets a new insertion point. A ruler click or `seek` overrides the clip start until you select again. Click the ruler to cue playback on the arrangement grid, or Command-click for free placement. Press Space to play from the cue. During playback a click jumps immediately. Stop returns to zero. Double-click to center the new playhead position. Playback leaves your view in place, and vertical scrolling moves the tracks without a scrollbar. Navigation preserves playback, selection and project state. Continuous lanes show the entire clip duration including rests.  An unsequenced sampler with Source off shows a single labeled source preview. Full sources show stereo audio at the decoded duration and can drift against the beat grid when tempos differ. Sequenced chops show the triggered portion of each waveform. Instrument clips show MIDI notes. If both are active, each has its own strip. Track meters show post-fader stereo peaks. M and S control mute and solo.

The small cap under the ruler marks the song end. Fit, project readback and whole-song export use the same boundary. Playback and recording can continue beyond it. A longer explicit export range can include effect tails.

Each audio source plays once. Enable **Loop Clip** on an audio region and extend the right edge to repeat it. Drag a MIDI placement’s right edge to shorten or repeat its source. Neither operation changes the source itself.

### Select, duplicate and audition a section

Drag from a gap or **Shift-drag** across clips to select time across tracks. The selection follows the arrangement grid. Hold **Command** during the drag for single-tick precision.

- **⌘D** copies the section immediately after itself, including rests, and selects the copy. Use **⌘Z** once to undo the whole edit. Occupied destinations are protected. Audio can be trimmed at the selection boundaries. Select entire MIDI placements.
- **⌘L** sets the loop brace to your selection. Press **Space** to play. With the same selection or no selection, **⌘L** toggles the brace. The **Loop** button always toggles the current brace independently of selection or playback.
- Drag the brace above the ruler numbers to move it. Drag an end to resize it, or drag across a free part of the upper edge to define a new loop. Hold **Command** to bypass snap. Orange means enabled. Gray keeps the bounds ready to reuse. Click below the brace to seek.
- **Escape** clears the range and releases audition. The Edit menu exposes all three actions. See [multitrack time ranges](CONTROL.md#multitrack-time-ranges) for agent commands.

### Edit individual clips

Audio regions can be moved, trimmed and split on the timeline. Select a track to edit below it. AU instruments show the piano roll directly. For a sampler choose **Sequencer**. Right-click the timeline to add independent MIDI clips. Existing single patterns are already editable at the start of the timeline. Drag a placement to move it (Command bypasses snapping), double-click to edit it and right-click to duplicate or delete. Drag a placement’s right edge to trim or extend it. Extension repeats the source only up to that edge. Right-click **Reset MIDI Length** for a single source pass.

In the piano roll, each placement has its own notes. Click to add a note, drag to move, drag the right edge to resize, or right-click to delete. The slider sets selected or new note velocity. Use the arrows to page by bar and − / + to shift pitch range. Follow tracks the playhead. Sampler rows show the currently mapped cut. Unmapped keys make no sound. Turn source playback off to hear just the sequenced slices.

- Set 30–300 integer BPM in 4/4. A tempo change stops and rewinds the shared transport. The editor snaps to eighths, sixteenths or thirty-seconds. Clip storage uses 960 ticks per quarter. Bars and beats display from 1, ticks from 0.
- A clip has 1–16 bars and up to 256 notes. Enabled controls clip playback separately from source playback. The bars selector sets the source length. A placement can be shorter or longer than that source. A legacy clip starts at transport zero. Pause, replacement and stop release sequenced notes. Resume waits for the next onset. A sequenced sampler note ends at its gate or the slice end, whichever comes first. Choke still applies across the track. Live keyboard hits retain one-shot behavior.
- Sequenced AU input uses MIDI channel 16. Use an omni or channel 16 patch and avoid live input on that channel. Plugin handling of channels, pedals and release tails varies. The host schedules sample offsets but does not provide plugin tempo sync.
- Save As writes version 10 for instrument-free MIDI tracks, version 9 for explicit MIDI placement durations or repeating audio and at least version 8 for linear audio arrangements. Keep a separate copy for older builds. Earlier projects open with one authored pass of previously infinite material. Relay reads version 1 as 120 BPM with empty clips, since legacy projects have no stored tempo. Set the correct tempo before adding notes. Keep a version 1 copy for older builds.

### Audio regions

Drag one audio file from Finder into a gap on an audio track or a sampler lane already converted to regions. Drop below the last track to create an audio track and place the clip in one undo step. The marker follows the arrangement grid. Hold **Command** to bypass snap. Existing clips stay in place. If the file extends past the next clip, Relay trims the new region to fit the gap. The original file stays intact.

Right-click a sample lane and choose **Convert to Audio Region**. Use **Loop Clip** on a region, then extend its right edge to repeat its source inside the clip. Use **Fit** to fit the arrangement. Click a region to
select it without changing MIDI focus. Drag its body to move it or an edge
to trim. Double-click inside to split. Edits follow the arrangement grid.
Hold Command to bypass snap. Right-click for duplicate into the next available gap, delete,
place a source in a gap, or return to sampler mode. Use **Edit → Undo
Project Edit** (⌘Z) to undo a batch. Dragging turns Follow off. Overlaps and trims
beyond the source are rejected.

Right-click a gap and choose **Place Audio File Here…** to add another file
to the same track. Relay uses as much of the file as fits before the next
region or the one-hour capacity limit. On a sampler lane, **Create Region from Audio File…**
starts at frame zero. Keyboard chops and the note clip still play the original
sample. The new audio uses the same track mix and can be split or trimmed
independently. Projects reference files by absolute path. Keep every source
available. Version 4 requires a build supporting MIDI placements and multiple sources.

Right-click a placed region and choose **Warp** to estimate the nearest
power-of-two beat length. For a known loop, use **Fit to Bars** or **Source
BPM…**. Under **Warp Mode**, use **Beats** for drums, **Stretch** for sustained
material or **Re-Pitch** to change speed and pitch together. On a selected
warped clip, double-click its bottom 10 points to add or remove a marker.
Drag a handle to retime that hit. Hold Command to bypass snap.
Double-click higher in the clip to split as before.

Only warped regions follow tempo. Existing clips and imported files keep
their original timing until enabled. Warp prepares a new waveform and
playback source in the background. Keep the original file available for
reopening. Leave room for expansion as clips cannot overlap. See the
[warp controls](CONTROL.md#audio-warping) for exact marker and tempo semantics.

The arrangement repeats in elapsed time, independent of the 16-bar note limit. See [region control](CONTROL.md#audio-regions)
for import, exact frame edits, selection and readback.

Rebuild with `make app` after closing the old desktop, then reopen Relay.
For offline acceptance, set `RELAY_REGIONS_FIXTURE` to the absolute path of
the Switchback Regions arrangement.json with its original stems and sibling
WAVs and run `make test-all RELAY_NO_HOST=1`. Without that local fixture
the synthetic schedule, interaction and control tests still run.

### Local sequencer commands

Use the active desktop session. Run `./relay tracks` to find stable IDs. `./relay clip TRACK` returns the clip, a revision token, trigger count, sampler mapping and loop status. `./relay clip-set TRACK REVISION FILE` takes the clip object alone as JSON, or use a dash for stdin. `./relay clip-double TRACK REVISION` appends one copy in place. Read back after edits. A stale revision fails, including after reopening a project. Review the newest clip before merging. Commands do not save to disk.

The clip object has integer bars, boolean enabled, loop set to false, and a notes array. Each note has integer tick (zero-based start), duration (positive ticks), key (0–127) and velocity (1–127). Same-key overlaps and notes extending beyond the clip are rejected. `./relay tempo BPM`, `./relay play`, `./relay pause` and `./relay stop` use the same transport as the editor. Status includes bar, beat, tick and BPM. Transport changes reach audio at the next callback.

Clip compilation, sorting and validation happen on the control thread. The renderer exchanges preallocated snapshots at block boundaries, rounds absolute ticks to frames, and merges scheduled events with live MIDI per destination. Tests exercise timing, publication, silent sample gates, document migration, editor geometry and command conflicts. Offline plugin state probes do not establish audible sequencer playback or hardware latency.

## Single-instrument CLI

Connect a keyboard before starting. Use a normal macOS Terminal with access to audio services. Start with your monitoring level low.

```sh
cd ~/Source/relay
make test
./relay open Serum2
```

This first live path targets one stereo instrument, the default output and up to 64 connected MIDI sources. Close the editor or run ./relay quit for a clean shutdown. If macOS audio services are unavailable use ./relay offline Serum2 for control work without playback. Leave that terminal open. In a second terminal or a Codex session opened in the same directory:

```sh
cd ~/Source/relay
./relay status
./relay list 'Main Vol'
./relay get 0
./relay save A
./relay set 0 0.24
./relay get 0
./relay restore A
./relay capture 5
./relay quit
```

Check the ID and range first. ID 0 is Main Vol on the tested Serum 2 build. The capture command requires live output. It overwrites .local/session/recent.wav with up to 28 seconds from a 30-second stereo buffer. Only the instrument output is captured.

## Compatibility

./relay plugins lists installed system AU bundles without opening them. ./relay probe 'BA-1' starts an isolated process to inspect the first component in that bundle and check one parameter against the plug-in's saved state. Only probe trusted plug-ins. A successful probe does not validate playback, the entire patch or the editor.

| Bundle | Parameters | Offline single-control snapshot test |
| --- | ---: | --- |
| Serum2 | 2622 | Passed |
| BA-1 | 45 | Passed |
| ValhallaRoomAU64 | 22 | Passed |
| ValhallaSupermassive | 18 | Passed |
| FabFilter Pro-Q 4 | 600 | State read returned -1 |

On the development machine, the restricted process could not reach the audio device or system registry. The offline fallback uses the installed AUv2 factory directly, with no host instance. Some plugins require a valid host and can reject calls or crash. Use the regular system host for final validation. Effects are probe-only. VST3, chains and arranging multiple independent clips per track are future work.

## State and tests

The local client atomically exchanges JSON files, with one outstanding request and a single host lock per session. Reads query the current AU value on demand. No push events yet. Plug-in state and values edited through Relay are stored in private local property lists. Live and offline sessions have separate slots. Clean shutdown saves last and startup recalls it. Force quits may lose changes.

With Relay closed, `make test` also uses a temporary standalone session and exercises Serum discovery, set/get, restore and a fresh process restart. Hardware acceptance is still pending. Check editor opening, moving a knob in both directions, physical MIDI input, increasing frame count, audible stereo output, playback of recent.wav and reopening after a clean quit. Pro-Q needs a second test with the system host.

## Engine checkpoints

The desktop and JSON commands share the same [project edit path](rust/README.md#project-core). The desktop Engine pairs the active RelayProject with an [ordered audio graph](rust/README.md#live-graph-and-track-lifetime). Rust owns the graph and its prepared track handles. Each Instrument owns its own AU state, parameter catalog, editor factory and overrides. Relay prepares audio and MIDI devices and scans plug-in metadata on workers during launch. The bundled Relay Chooser opens the native project and sample panels in a separate process with no audio engine. A worker validates project files and decodes up to four independent samples concurrently. The worker prepares a detached track graph including AU state. The main thread verifies the document revision before publishing. During replacement, reordering or track removal it claims exclusive access between callbacks and retires old tracks after publishing the new graph. A callback crossing that boundary emits silence without waiting. If a callback already owns the graph, the edit uses the Core Audio stop/start barrier. The capture ring uses atomic stereo pairs and rejects overwritten reads. File I/O stays outside the render callback.

Relay watches CoreMIDI for input changes and connects up to 64 online sources. A serial device queue handles enumeration and connection changes. Connected sources keep stable slots when devices reorder. Disconnecting a source retires its slot generation. The next audio block releases that source's presses and lifts sustain or sostenuto only when no other source still owns the pedal. The renderer ignores delayed messages from previous connections. Sampler one-shots keep their normal playback tails. The `midiSources` status field counts successful connections.

Sources submit timestamped events to a fixed queue. The renderer uses the preceding input block to preserve within-block spacing at the cost of roughly one buffer of live input latency. Late events start at frame zero. The host passes sample offsets to AUv2 instruments. Individual plug-ins may quantize them internally.

Each press remembers its source, channel, key and original track. Matching releases use FIFO order even after selection changes. Sustain and sostenuto releases reach their prior owners. A removed track's pending releases cannot target a replacement. Limits are 512 pending presses and 2048 queued events. Queue overload, overlapping producers or a failed AU MIDI call request a panic reset. Status reports per-track successful note counts, plus host-wide held presses, unmatched releases, drops and resets. A held press can refer to an unarmed or removed track. Panic is an emergency reset, not part of normal track selection.

Run `make test` for project, scheduling, routing, concurrency, offline mixing and plug-in checks. The mixer benchmark uses silent sample fixtures at 48 kHz and reports elapsed times for 3000 blocks each at 64, 128 and 256 frames. It measures the mixer and capture path, excluding hardware and third-party DSP. Timing is informational because scheduler load varies.

Run `make test` for desktop and Rust release tests. `make test-all` is an alias. Use `make test-desktop` or `make test-rust` for just one suite. With a trusted sampler-only project, `RELAY_TEST_PROJECT="/absolute/path/to/session.relayproject" make test-all` also compares the desktop renderer against the offline Rust session using the shared decoder. See [Rust validation](rust/README.md) for coverage and limits.

Run `make undefined-check`, `make thread-check` and `make address-check` separately for instrumentation. On this Mac the MIDI undefined-behavior check passed. ThreadSanitizer failed interceptor initialization and AddressSanitizer stalled in shadow memory setup before the tests started. Both checks remain unverified. Hardware acceptance includes unplugging a controller during sustain, checking the source count and reconnecting without restarting, playing repeated keys, switching between instruments with a key held, releasing sustain after switching, checking audible tails, and monitoring counters. Offline Pro-Q state capture still fails with -1.

### Live check on the stabilized desktop build

With Serum 2 and XO restored at 44.1 kHz, a live switch from Serum to XO left one key held and the master signal active. Releasing it on XO brought the held count and peak to zero. XO stayed at 12 presses and 12 releases. Returning to Serum showed 272 presses and 272 releases. Further rapid and overlapping input returned to silence at 291 and 298 paired events. No reported drops, unmatched releases, AU MIDI errors or panic resets appeared during the check.

The default output buffer measured 512 frames, about 11.6 ms of scheduling lookback. Total keyboard-to-speaker latency and subjective feel remain unmeasured. The live counters do not identify individual keys or pedal events. Physical sustain behavior and audible tails still require listener confirmation.

## Playing chops

**Full** shows both channels of the decoded sample. **Slice** fits the selected region. **Attack** focuses on its first 800 frames or fewer. Scroll vertically or pinch to zoom around the pointer and horizontally to pan. Display gain changes the drawing only. Each physical pixel column preserves both extrema per channel. At one or fewer frames per pixel the trace connects individual samples.

Load a sample, select its track and choose **4**, **8**, **16** or **32** to divide the entire file equally. Reset restores a single region. Option-click inside the large waveform to split, drag a marker to move it, or right-click a marker to merge. Click inside a region to audition. Sampler Undo is available when the latest shared action belongs to that sampler.

The first key defaults to MIDI 48 (C3 with middle C named C4). The following chromatic keys play successive chops. Press a key and click **Use last key** to remap, or choose the first key from the menu. Each velocity-sensitive trigger plays through to its end with short edge fades. Enable **Choke** in a sampler to have each mapped key or waveform audition replace its previous chop with a roughly 1 ms fade. This switch is saved per sampler and leaves full loops, other tracks and instruments alone. With Choke off (the default), up to 16 hits can overlap per track. Additional hits replace the oldest. Edits stop active hits on the affected track. Source playback is independent and can layer full-file playback with keyboard hits.

Projects store normalized boundaries, first key and the Source switch. Older samples open as a single chop. Keep source files in place. The transport starts stopped on reopen. For a local WAV acceptance test, build with `make build/sample-file-test` and run `build/sample-file-test /path/to/sample.wav`. This checks saved and reopened slices without opening an output device. It requires at least 16 decoded frames.

## Performance and observability

See the [test bench](tests/README.md) for regression coverage, repeatable before/after benchmarks and hardware checks. Click the small MIDI input square beside the tempo or use **View → Diagnostics** (⌘I) to see connected MIDI inputs, selected track note counts, audio settings, DSP and overruns. The square flashes for incoming MIDI channel messages. The DSP indicator shows callback work divided by available buffer time, averaged over about 250 ms. The overrun counter counts callbacks whose measured work exceeded their buffer duration since launch. Device underruns and scheduling delays can occur independently. The render object in `./relay status` also includes the lifetime peak percentage, recent buffer size and callback errors.

Desktop sample import and project sample decoding run in the background. A project installs only after every sample is ready. Editing or saving the previous session during a pending project load invalidates that load. Individual AU imports use the same worker and revision guard. Graph publication and plug-in editors stay on the main thread.

Click a gap to set an insertion point without seeking or changing the MIDI input destination.
Arrows move by track or grid step. Shift-click or Shift-arrows extend a time selection.
Drag from a gap or Shift-drag across occupied tracks. Command-click toggles individual clips.
Command-A selects all placed clips. Space starts at the point or earliest selected clip.


Use Command-X/C to cut or copy a clip set or time range. Click a gap and press Command-V to paste.
Delete leaves a gap. Command-D duplicates. Command-E splits at the insertion point or both range
edges. Shift-Command-M creates a MIDI clip. Left and Right nudge selected clips by one grid step.
Option-drag a clip body to copy it. Edits that overlap another placement are rejected.

Drag a clip vertically to move between compatible tracks while retaining its exact position.
Option-drag copies instead. Run `make benchmark-arrangement` to time 2,000-placement edits
in an isolated offscreen fixture. Each row reports iteration, action and elapsed milliseconds.
