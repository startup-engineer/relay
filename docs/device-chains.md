# Device chains in Relay

Implementation notes for [inserts](https://github.com/startup-engineer/relay/issues/27) and [routing](https://github.com/startup-engineer/relay/issues/28). Version 5 stores insert chains and return routing. Earlier projects retain their minimum format until these features are used. See [CONTROL.md](../CONTROL.md) for shipped behavior.

## The sound path

```text
keyboard + sequencer ─┐
                      ├─ track source → inserts in order → gain / pan / mute / solo → meter → sum
arrangement audio ────┘
```

Keep one existing source per track. Audio regions, the sampled loop and keyboard chops share the sampler output. An instrument receives MIDI. Both kinds of track feed the same stereo insert path. This lets a producer put a delay on a chopped vocal, move it before the filter and hear the change without rebuilding the sampler or losing held notes.

Keep track order and insert order separate. Start with a linear list per track. The routing plan treats a track and its inserts as one processing node. The list remains usable without exposing cables or a routing matrix in the default editor.

## Identity and recall

- Address a device by a persistent instance ID, independent of slot, component name and track position. Two identical filters must remain distinguishable. A move preserves the ID, a copy gets a new one, and undo restores the original. Reserve a stable source address per track for current instrument commands.
- Version 5 adds an optional ordered list to each track. Each entry carries its ID, component identity (type, subtype, manufacturer), bypass flag, serialized state and explicit parameter overrides. Names are display metadata. Capture live state on save and before removal. Restore state before overrides. Keep old projects without inserts readable and writable at the existing minimum version.
- Validate identities and ordered edits in the Rust project core. Keep opaque AU data in the host document alongside the existing instrument state. Only one committed document revision is visible. Readback includes effective order, parameter addresses and availability. Report observed latency, tail and errors as runtime information.
- A failed add, open or replay must leave the existing session, history cursor and save path intact. Missing plug-ins currently block open or replay. Recovery with a disabled placeholder remains future work. Preserve the original plug-in data on failure.

## Publication and real-time work

1. AppKit and agents submit the same intent with a revision and stable targets. Prepare only changed devices on the existing setup path. Keep editor windows on the main thread. Check the revision and target identities again after any asynchronous step.
2. Rust owns the ordered render plan. Reuse live resources by identity. The macOS bridge owns AU setup, editor and state calls. Preserve the [track graph](../rust/live/src/graph.rs) ownership rules. Prepare a replacement order off the callback and swap it under the existing exclusive render claim. A reorder must preserve device memory and tails. Retire removed resources after release. A busy claim must leave the old plan active.
3. Split source production from the silence shortcut in [RenderBlock](../Sources/Relay/Engine.h). For an empty chain retain today's path. Otherwise provide initialized stereo planes even on a region gap or silent AU result. Give each effect the previous result as input and a distinct output pair. Preallocate two alternating stereo buffers per serial render worker at the maximum block size. Expose only the current block to the AU input callback. Never pull the track recursively.
4. Continue advancing muted tracks. Process silence for active effects so delays, reverbs and generators work. Do not infer a finished tail from an idle sampler. Keep existing MIDI offsets, frame count and device sample time across transport wraps. On render failure discard partial output, preserve the valid dry path and publish an error counter. No allocation, locking, logging, UI dispatch or object disposal in the callback.
5. Publish one inverse per committed operation through [project history](arrangement-edits.md). Reorder stores previous order, bypass stores the prior flag, and removal retains the device descriptor and state. Bound retained state by bytes as well as action count. A parameter gesture stores its endpoints. Guard replay against unobserved edits in a native editor.

## Delivery gates

| Phase | What to prove before merging |
| --- | --- |
| 1. Document and edit model | Two identical devices, stable IDs after reorder, invalid targets, stale revisions, divergent history, exact save/reopen and unchanged legacy documents. No AU needed. |
| 2. Stereo render path | Use deterministic gain and offset test processors whose order changes the result. Check impulse timing, dry bypass, gap tails, channel isolation, varying block sizes, failed render, no extra work for empty chains and no deadline misses in the 32-track bench. |
| 3. AU bridge and controls | Add, inspect, reorder, bypass, edit, remove and undo from both the track inspector and control channel. Verify state recall with a system effect and live swaps during playback. Use existing operation receipts for setup. Keep edits targetable without selecting a track. |
| 4. Latency and routing | Sum serial latencies and delay shorter paths at each mix point. Keep bypass, wet and failure paths time-aligned. Test dry/wet cancellation, changing latency, multiple sends and return tails. Reject cycles before publication. |

## Playback policy and limits

The selected track's FX tab exposes an ordered stereo AUv2 chain. When bypass changes, Relay fades to or from aligned dry over 64 frames. Bypassed processors continue to receive input. Gaps and Stop allow tails to ring. Panic resets effect processing and clears delay history.

Post-fader sends use sparse dictionaries of return IDs. Rust builds a topological order, checks for cycles and computes arrival frames before publication. Each track shares a delay line across its outgoing paths. The longest compensated path can be 96,000 frames. A return consumes no live MIDI and can feed another return. There is no feedback routing, sidechain input, surround layout or offline export yet.

The tests exercise offline Audio Units, graph replacement and timing separately. The engine can report deadline misses under load. An offline benchmark does not establish a safe plug-in count for a particular audio device.
