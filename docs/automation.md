# Arrangement automation

[Issue 29](https://github.com/startup-engineer/relay/issues/29) tracks delivery. The [Rust curve module](../rust/src/automation.rs) is the first milestone. The desktop does not yet publish or play lanes. Existing projects and the CLI are unchanged.

## Curve contract

A track ID and a target identify a lane. Gain and pan belong to the track. Sends address a return by track ID. An instrument parameter belongs to the track source. An insert parameter uses the instance UUID and parameter ID. Reordering two identical effects must preserve each lane's destination. The Rust model checks structural identity. The host must also validate the active component, parameter address, range and write capability before enabling playback.

Points have absolute arrangement ticks at 960 PPQ. A point holds its value or starts a straight ramp toward the next point. The first and last values extend to the ends of the arrangement. The manual value remains separate so removing or disabling a lane restores the mix. Gain and sends use linear amplitude, pan uses −1 to +1 and plug-in parameters use native units. Stepped parameters need hold segments.

The editor and agent should submit the same revision-checked batch. Points are addressed by tick within that revision. Adding onto an occupied tick or moving a missing point rejects the whole batch. Removing the last point requires deleting the lane. Immutable point arrays allow history to retain the previous curve. Use a local preview during a drag and commit one gesture. For bulk replacement pass a sorted array directly to the constructor.

The evaluator uses the engine's absolute frame rounding and transport loop window. Each continuous span starts with a binary search, then visits only the points it crosses. Seeks need no replay from bar one. The caller supplies a buffer and a clock matching the block tempo. A stationary block holds the value at the cursor. Rendering performs no allocation or lookup by name.

## Integration order

1. **Curve core** is covered by the Rust automation and document tests. They exercise point edits, duplicate effects, reordered returns, large seeks, two wraps in a callback and irregular block sizes.
2. **Project and control** should persist sparse lanes, validate all references before publication and share one undo action across each batch. Cover save, reopen, removal and restore of a referenced device. Preserve existing file versions for projects without lanes.
3. **Playback** should start with gain and pan, then add sends and Audio Units. Keep static channels on the current fast path. Keep an automated send connected through zero to avoid topology changes on the audio thread. Check AU scheduling support per parameter. Report any block-rate fallback to callers. Compare rendered impulses, capture output and measure deadline misses with and without active lanes.
4. **Arrangement editor** should reveal lanes from the corresponding control, share the timeline transform and draw only visible segments. Verify point dragging, snapping, precision entry, undo and simultaneous agent edits against the same saved project.
