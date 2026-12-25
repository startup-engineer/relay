# Relay roadmap

Relay is a native macOS production environment that producers and external agents operate together. Keep models, credentials and chat outside the application. Both operators should see the same project, use the same edit rules and be able to undo each other's work.

The [milestones](https://github.com/startup-engineer/relay/milestones) track delivery. The order below is a recommendation. Each issue specifies acceptance criteria and dependencies. The [desktop guide](README.md) and [control reference](CONTROL.md) describe what works today.

## Baseline

- The Rust desktop engine owns transport, sequencing and graph lifecycle. The Objective-C++ host connects AppKit, Core Audio, MIDI and AUv2 instruments. Rust is the sole engine for the desktop, standalone host and benchmarks.
- Projects support multitrack mixing, sampler cuts and keyboard mapping, instrument state, a piano roll, nondestructive audio regions, continuous navigation and stereo capture.
- The CLI and local JSON channel support revision checks, asynchronous work, snapshots, live edits, readback and interruptible view transitions.
- External clients can identify their edits in Diagnostics and history. Reversible multi-command batches and synchronized demo capture remain open. Keep conversation and inference in the external client.

## 1. Arrangement editing

### Shipped

- [Multiple MIDI clips per track](https://github.com/startup-engineer/relay/issues/23) and [multiple audio sources per track](https://github.com/startup-engineer/relay/issues/24) use project format 4.
- [Shared history](CONTROL.md#arrangement-history) covers regions, MIDI, colors, mixer and sampler edits, renaming and track order. A fader drag is one action. Undo and redo share a 32-action limit and a 256 MiB budget for referenced region media.

### Next

1. [Range selection, duplication and loop editing](https://github.com/startup-engineer/relay/issues/25). The [planner](Sources/Relay/ArrangementRange.h) can calculate a mixed audio and MIDI copy without modifying the session. The next milestone is to apply it safely. Verify that one duplicate across several tracks creates one undo step, and a conflict on the last track changes nothing. Then expose the same operation in the timeline and control API, with range audition independent of project edits.
2. [Project-wide undo and redo](https://github.com/startup-engineer/relay/issues/26). Track creation, deletion, tempo and instrument state still need coverage. Test restoring track identity, order, media and plug-in settings after removal. If a device cannot be restored, preserve the current session and history position.

The [arrangement edit contract](docs/arrangement-edits.md) describes how both efforts share validation and playback publication. The next user-facing test is to select a section, duplicate it across tracks, loop the copy and undo the whole duplication in one step.

## 2. Device chains and routing

- [Ordered AU effect inserts, bypass and recall](https://github.com/startup-engineer/relay/issues/27)
- [Latency compensation, sends and returns](https://github.com/startup-engineer/relay/issues/28)

## 3. Automation

- [Editable automation lanes for mix and device parameters](https://github.com/startup-engineer/relay/issues/29)

## 4. Recording and export

- [Record MIDI and audio takes into the arrangement](https://github.com/startup-engineer/relay/issues/30)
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
- Budget decoded media and retained undo data in bytes. Track streaming and eviction before raising the two-minute source or 4,096-region per lane limits. Current source sharing still keeps referenced audio in RAM.
- Test conflicting edits from multiple clients, cancellation where supported and recovery after failures. Keep full readback available while adding incremental queries for large projects.

Time stretching and warping remain candidates after media placement and source references stabilize. They have no scheduled milestone.
