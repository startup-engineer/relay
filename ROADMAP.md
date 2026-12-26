# Relay roadmap

Relay is a native macOS production environment that producers and external agents operate together. Keep models, credentials and chat outside the application. Both operators should see the same project, use the same edit rules and be able to undo each other's work.

The [milestones](https://github.com/startup-engineer/relay/milestones) track delivery. The order below is a recommendation. Each issue specifies acceptance criteria and dependencies. The [desktop guide](README.md) and [control reference](CONTROL.md) describe what works today.

## Current position

Linear arrangement shipped in [#114](https://github.com/startup-engineer/relay/pull/114) through [#117](https://github.com/startup-engineer/relay/pull/117). The transport loop is optional. Repeating audio and MIDI clips have visible ends. Fit, the ruler and whole-song rendering share one song boundary. Explicit ranges remain available for tails.

**Current focus — produce a track in Relay.** Build a contrasting second phrase, arrange it into sections, automate the transitions and capture a stereo reference. Log where the workflow gets in the way before committing to the next engineering milestone.

| Workflow | Available on main | Remaining work |
|---|---|---|
| Write and arrange | Sampler chops, AU instruments, piano roll, audio and MIDI clips, ranges, duplication and loop audition | Advanced note editing below |
| Warp | [Warp markers, tempo follow, Beats, Stretch and Re-Pitch](CONTROL.md#audio-warping) | Automatic tempo and downbeat detection. Revisit stretch quality later |
| Mix | Inserts, sends, returns, delay compensation and editable automation | Record gestures, curves, clip envelopes and more targets |
| Record | Audio and MIDI recording, loop passes, MIDI overdub, resampling | Hardware latency verification. Take lanes and comping deferred |
| Finish | Stereo capture, internal recording and [headless stereo WAV export](CONTROL.md#headless-mix-render) | Stems, bounce and reversible freeze |
| Collaborate and scale | [Named sessions](CONTROL.md#named-sessions), shared undo, revision-checked CLI and JSON, UI control, disk streaming and [resource accounting](docs/media-resources.md) | Native plug-in history, typed SDK, optional MCP, resource enforcement and profiling |

### Engineering backlog

Keep these milestones in the [implementation plan](PLAN.md) while production takes priority.

1. **Advanced MIDI editing** in four stages. Add marquee and group editing, a velocity lane with ramps, quantization with strength, swing and note-end options, then seeded timing and velocity humanization. Preview from the original notes and commit one undoable action through either the UI or API.
2. **Bounce, export and freeze.** Add stem export and cancellation, bounce to an editable audio track, then freeze and restore the original chain.
3. **Stretch quality follow-up.** The [comparison bench](tests/listen/README.md) covers ordinary tempo changes and 0.5×, 2× and 4× durations. Keep Signalsmith and Rubber Band as offline references. Revisit adoption after listening in real productions.

## Baseline

- The Rust desktop engine owns transport, sequencing and graph lifecycle. The Objective-C++ host connects AppKit, Core Audio, MIDI and AUv2 instruments. Rust is the sole engine for the desktop, standalone host and benchmarks.
- Projects support multitrack mixing, sampler cuts and keyboard mapping, instrument state, a piano roll, nondestructive audio regions, continuous navigation and stereo capture.
- The CLI and local JSON channel support revision checks, asynchronous work, snapshots, live edits, readback and interruptible view transitions.
- External clients can identify their edits in Diagnostics and history. Reversible multi-command batches and synchronized demo capture remain open. Keep conversation and inference in the external client.

## 1. Arrangement editing

### Shipped

- [Multiple MIDI clips per track](https://github.com/startup-engineer/relay/issues/23) and [multiple audio sources per track](https://github.com/startup-engineer/relay/issues/24) use project format 4.
- [Shared history](CONTROL.md#arrangement-history) covers regions, MIDI, colors, mixer and sampler edits, tempo, AU parameter writes, track creation and removal, renaming and track order. A fader drag is one action. Undo and redo share a 32-action limit and a 256 MiB budget for retained samples, region sources and AU track archives.
- [Multitrack ranges](https://github.com/startup-engineer/relay/issues/25) support snapped or free selection, mixed audio and MIDI duplication in one undo step, and transient loop audition. Desktop and [agent actions](CONTROL.md#multitrack-time-ranges) share validation and playback publication.

### Remaining history work

1. [Project-wide undo and redo](https://github.com/startup-engineer/relay/issues/26). Native editor gestures and full preset replacement still need a safe replay policy. Verify that recall cannot overwrite intervening edits.

The [arrangement edit contract](docs/arrangement-edits.md) describes the validation and publication rules for future edits.

## 2. Device chains and routing

Shipped in version 5. See the [device-chain implementation](docs/device-chains.md) for the signal path, ownership and verification gates.

- [Ordered AU effect inserts, bypass and recall](https://github.com/startup-engineer/relay/issues/27)
- [Latency compensation, sends and returns](https://github.com/startup-engineer/relay/issues/28)

## 3. Automation

Shipped in project format 6. The [automation editor and playback engine](docs/automation.md) support gain, pan, mute, sends and eligible AU instrument and insert parameters. The desktop and external agents share revision checks, undo and project recall. Projects without automation retain their minimum required format.

Gesture recording, curved segments, clip envelopes and broader parameter coverage remain open. Each new target needs a stable address, safe playback and verifiable readback.

- [Editable automation lanes for mix and device parameters](https://github.com/startup-engineer/relay/issues/29)

## 4. Recording and export

MIDI arming, monitoring, linear recording, loop recording and overdub have shipped. Audio input, monitoring, loop recording and internal resampling now use the same arrangement. Interface latency still needs hardware validation. Headless rendering reuses the playback graph. Add reversible freeze after mix and stem export.

- [Recording into the arrangement — hardware validation remaining](https://github.com/startup-engineer/relay/issues/30)
- [Render mixes and stems, freeze and unfreeze tracks](https://github.com/startup-engineer/relay/issues/31)

## 5. External collaboration

- [Provider-independent control and subtle activity feedback](https://github.com/startup-engineer/relay/issues/13)
- [Typed client and optional MCP adapter](https://github.com/startup-engineer/relay/issues/32)
- [Reversible audition and attributed edit batches](https://github.com/startup-engineer/relay/issues/33)
- [Repeatable rehearsal and synchronized demo capture](https://github.com/startup-engineer/relay/issues/34)

## Across milestones

Keep file I/O, allocation and compilation off the render callback. Preserve existing sessions and project compatibility. Add regression tests, exercise the Rust core and desktop bridge and document control changes and hardware limits. Track [project-open and uncached waveform performance](https://github.com/startup-engineer/relay/issues/7) alongside feature work.

### Scaling checks for every milestone

- Exercise sparse and dense projects. Report track, region, note and media counts with load latency, peak memory, UI frame gaps and audio overruns. Separate cold and warm runs. Compare the same fixture and device before and after changes.
- Index by time and draw only visible material. Prepare playback outside the callback and measure handoff cost independently of song length. Keep the large-lane and publication tests in the regression suite.
- Long arrangement audio now streams with bounded per-source caches. Budget aggregate RAM, file descriptors, temporary disk and retained history across unique sources before expanding the one-hour timeline or 4,096-region lane limits.
- Test conflicting edits from multiple clients, cancellation where supported and recovery after failures. Keep full readback available while adding incremental queries for large projects.

Warp and freeze renders must participate in project-wide media accounting.
