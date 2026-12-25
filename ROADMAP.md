# Relay roadmap

Relay is a native macOS production environment that producers and external agents operate together. Keep models, credentials and chat outside the application. Both operators should see the same project, use the same edit rules and be able to undo each other's work.

The [milestones](https://github.com/startup-engineer/relay/milestones) track delivery. The order below is a recommendation. Each issue specifies acceptance criteria and dependencies. The [desktop guide](README.md) and [control reference](CONTROL.md) describe what works today.

## Baseline

- The Rust desktop engine owns transport, sequencing and graph lifecycle. The Objective-C++ host connects AppKit, Core Audio, MIDI and AUv2 instruments. The native fallback remains a regression target.
- Projects support multitrack mixing, sampler cuts and keyboard mapping, instrument state, a piano roll, nondestructive audio regions, continuous navigation and stereo capture.
- The CLI and local JSON channel support revision checks, asynchronous work, snapshots, live edits, readback and interruptible view transitions.
- The original demo plan delivered navigation and transitions. External control replaces the proposed embedded conversation panel. Rehearsal, synchronized presentation capture and attributed edits remain open.

## 1. Arrangement editing

Make a whole song editable in one project. Start with independent MIDI placements and media references. Then extend selection, looping and history across both.

- [Multiple MIDI clips per track](https://github.com/startup-engineer/relay/issues/23)
- [Multiple audio sources per track](https://github.com/startup-engineer/relay/issues/24)
- [Shared range selection, duplication and loop editing](https://github.com/startup-engineer/relay/issues/25)
- [Project-wide undo and redo](https://github.com/startup-engineer/relay/issues/26)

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

Keep file I/O, allocation and compilation off the render callback. Preserve existing sessions and project compatibility. Add regression tests, exercise both engines and document control changes and hardware limits. Track [project-open and uncached waveform performance](https://github.com/startup-engineer/relay/issues/7) alongside feature work.

Time stretching and warping remain candidates after media placement and source references stabilize. They have no scheduled milestone.
