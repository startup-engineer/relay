# Arrangement edit contract

Decision for #25, #26 and #7. This describes the target and integration gates. See CONTROL.md for shipped commands.

## One writer, shared edits

RelayProject is the committed document. The desktop main thread serializes edits from AppKit and the control channel. Both call the same domain operations. A selection or audition loop is transient view or transport state. Changing one must leave the project revision, dirty flag and redo stack alone.

1. Capture the session revision and stable track and clip IDs. Treat UI row numbers as temporary. Capture optional external attribution at dispatch. Keep it with the edit through async completion.
2. Plan against immutable document data. Return only affected track fields keyed by ID and any changed arrangement header. Missing fields mean unchanged. Explicit null clears a field. Keep references to immutable media separate from the serializable document.
3. Validate every target and prepare affected playback schedules before publication. Decode files on workers. Reject stale revisions again after async work. No I/O, allocation, schedule compilation, waiting or media destruction on the audio callback.
4. Publish one batch at a block boundary. A mixed batch needs one shared boundary for audio and MIDI. Today's MIDI publish compiles inside the call, so separate preparation from publication before enabling mixed commits. Never implement a batch as a loop of independently observable commands.
5. Install the document, record history, advance the revision once and refresh affected lanes. Any validation failure, conflict or busy gate leaves document, render state and history unchanged. Retire old resources outside the gate.

## History

Record one reversible action per committed gesture or agent batch. Store exact changed fields and shared media handles needed in each direction. Never retain playback pointers or duplicate decoded PCM. Undo and redo use the same validation and publication as forward edits. Move the history cursor only after success. New edits invalidate redo. Replaying an action advances the revision even when restoring identical content.

Actions carry an immutable inverse patch and a domain replay function. The shared cursor never selects an implementation from a string tag. Add a new action by implementing its validated apply path, capturing the inverse before mutation and registering replay at the successful commit. Replay must produce the next inverse. A compound edit needs its own atomic apply path. Calling several independent actions and grouping the history afterwards cannot guarantee rollback.

Keep the 32-entry bound and the 256 MiB shared media and archive budget. Include explicit media handles with every inverse that retains them. Charge AU archives at the byte length of the retained binary property list. Measure any future large payload type before enabling it. Track savepoints separately from monotonic conflict revisions. Opening a different project resets history. Unsupported destructive edits must invalidate incompatible history. Preserve kind-specific undo commands and reject attempts to skip a newer action. Track removal captures AU state before retirement. Restore a fresh instance on a worker and verify the revision again before publishing it.

## Time and identity

Use half-open [startTick, endTick) ranges at 960 PPQ with explicit track IDs. Snap endpoints once via BeatClock, then convert absolute boundaries to document frames at the arrangement rate. Avoid accumulating rounded beat lengths. Region offsets remain source-relative. A duplicate receives a fresh stable ID and reuses the source. Preserve rests and clip-local timing. Reject collisions on any participating lane. Never silently overwrite, truncate or expand a repeating pattern. Reject partial MIDI placements. Use the same placement view for single patterns at tick zero and explicit placements. A full sampler pass blocks duplication only where the selected or destination range intersects it.

## Parallel delivery gates

- Range planning owns pure selection, mapping, collision detection and tests. A preview must have no side effects. Enable writes only after testing atomic publication and one-step undo for a mixed batch.
- History owns the cursor, inverse capture, replay, menus and revision-checked commands. Regions, MIDI, colors, mixer, sampler, track names and ordering share the cursor. Track creation and removal share that cursor, with async replay for instrument loading.
- Performance owns measurement and resource accounting. Separate worker time, main-thread install, first display and steady-state paint. Compare matched fixtures and report cold runs separately. Change ownership or cache eviction only with evidence and safe retention through undo.
- Integration owns the shared commit boundary. Test the core and desktop bridge with late failure in a multi-track batch, stale client revisions, exact undo/redo, save/reopen, sparse and dense lanes, and callback timing. Keep the running production session out of agent tests.
