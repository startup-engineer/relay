# Arrangement automation

Press **A** or choose **View → Automation Mode**. Right-click gain, pan, mute or a send and choose **Show Automation**. Each track displays one parameter at a time. Its chooser lists mixer controls, instrument parameters and each insert separately. All enabled lanes play together.

- Click to add a breakpoint or drag an existing point. Timing follows the arrangement grid. Hold Command for free timing or Shift for finer values.
- Double-click a breakpoint to remove it. Right-click to type a value, choose linear or hold, disable or re-enable the lane, or delete it.
- A manual mix gesture disables the corresponding lane and preserves the points. Undo restores both. Re-enable from the chooser or use the [control API](../CONTROL.md#arrangement-automation).
- Disable an automated AU parameter before a direct parameter edit. Native plug-in gestures do not write breakpoints and playback may overwrite them.

The interaction model draws on [Live’s automation envelopes](https://www.ableton.com/en/live-manual/12/automation-and-editing-envelopes/). Relay currently edits arrangement breakpoints. Live recording of control movements, clip envelopes, curved segments, tempo, solo, plug-in bypass and sampler mapping are outside this release.

## Curve contract

A track ID and a target identify a lane. Gain, pan and mute belong to the track. Sends address a return by track ID. An instrument parameter belongs to the track source. An insert parameter uses the instance UUID and parameter ID. Reordering two identical effects must preserve each lane's destination. The Rust model checks structural identity. The host must also validate the active component, parameter address, range and write capability before enabling playback.

Points have absolute arrangement ticks at 960 PPQ. A point holds its value or starts a straight ramp toward the next point. The first and last values extend to the ends of the arrangement. The manual value remains separate so removing or disabling a lane restores the mix. Gain and sends use linear amplitude, pan uses −1 to +1 and plug-in parameters use native units. Stepped parameters need hold segments.

The editor and agent submit the same revision-checked batch. Points are addressed by tick within that revision. Duplicate ticks and stale revisions reject the whole batch. Removing the last point requires deleting the lane. Immutable point arrays allow history to retain the previous curve. Use a local preview during a drag and commit one gesture. For bulk replacement pass a sorted array directly to the constructor.

The evaluator uses the engine's absolute frame rounding and transport loop window. Each continuous span starts with a binary search, then visits only the points it crosses. Seeks need no replay from bar one. The caller supplies a buffer and a clock matching the block tempo. A stationary block holds the value at the cursor. Rendering performs no allocation or lookup by name.

## Playback and extensions

The project stores sparse lanes in version 6. The host validates references, ranges, stepped values and send cycles before publication. Mixer curves compile into the Rust route plan. Zero-level automated sends stay connected and delay compensation follows each tap. The normal mix path remains available without automation. The control thread prepares immutable plans and publishes them under exclusive render access. The callback never waits for a publication.

The AU host discovers eligible global parameters from the installed component. Boolean and indexed controls use hold. Ramp-capable controls schedule up to 256 segments per parameter per block. Other parameters update at the block boundary. A scheduling error or segment overflow falls back to block updates until the plan is rebuilt. Inspect automationStatus for mode and errors. A plug-in can accept a change without producing an audible result.

To add a target, define stable identity and native range, expose discovery and readback, validate persisted references, and bind a bounded render operation. Include a manual base, undo, target removal and save/reopen tests. Controls that allocate or rebuild a graph need an explicit safe execution strategy before exposure.

## Delivery and follow-up

[Issue #29](https://github.com/startup-engineer/relay/issues/29) shipped in four steps. [Curves](https://github.com/startup-engineer/relay/pull/76) established timing and identity. [Project and control](https://github.com/startup-engineer/relay/pull/77) added validation, persistence and history. [Playback](https://github.com/startup-engineer/relay/pull/78) bound mixer and AU targets. [The editor](https://github.com/startup-engineer/relay/pull/79) added desktop gestures and agent-controlled lane display.

For gesture recording, reuse the [planned timestamped take workflow](../PLAN.md#1-record-midi-takes). Decide how a pass preserves existing points outside the recorded interval before enabling writes. Test overrides, discontinuities at punch boundaries, loop passes and undo. Treat tempo separately because it changes the clock that evaluates every lane.

## Regression checks

Run `make test RELAY_NO_HOST=1` alongside a session. This skips the standalone host. Rust curve tests cover irregular blocks, seeks and wraps. Engine fixtures exercise delayed sends, impulses and 125 simultaneous lanes. Apple Delay tests cover offline audio, base restoration and recall when available. Desktop tests exercise gestures, concurrent edits and rendering a small window into a large lane.
