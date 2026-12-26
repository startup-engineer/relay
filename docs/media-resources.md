# Project media resources · first milestone

Ship a read-only, on-demand `./relay resources` command with matching JSON discovery. This can run alongside warping without changing playback, undo, project files or default limits. Establish reliable measurements before setting admission and eviction rules.

## Existing ownership

- `Sources/Relay/Regions.h` shares additional source objects by exact path at load. `RegionControl.mm` reuses live objects on placement. `Engine.h` gives each sampler a separate primary. Deleted and reimported paths can have distinct live and history allocations.
- `ArrangementHistory.mm` already limits history to 32 steps and 256 MiB. Its counted set deduplicates assets across both stacks. It also charges serialized archives. History can overlap live assets, so adding `historyMediaBytes` to track totals overcounts. Preserve these existing fields and semantics.
- `AudioRecording.mm` retains pending take assets across placement failures. Include them until commit or discard.

## Accounting contract

On the main control thread, outside render access, visit nonempty voice primaries, each schedule’s sources, pending recording assets and history.retained. Build a request-local table by RegionAsset object identity with live, pending and history flags. Never retain assets beyond the request. Report unique totals plus disjoint live, pending-only and history-only buckets in that priority order. Sum archiveBytes from undo and redo separately. Include revision and a pending-state flag. Do not poll from the UI timer or block audio.

Expose asset counts, resident PCM capacity, waveform budget, stream cache budget, temporary backing bytes and owned stream descriptor count. Reuse RegionAsset.storageBytes via a single breakdown helper. StreamWaveform.h precharges detail and rust/live/src/stream.rs charges potential pages before allocation. Label these as budgets, not RSS. Each current stream owns one Rust file and one waveform duplicate. Converted backing is one unlinked stereo float file per asset, 8 × normalized frames logical bytes, counted once. Direct files contribute zero temporary bytes. No stat calls or filesystem scans. Exclude worker staging, short-lived scratch, recording in progress, OS cache, AU internals and user media files from reported totals. Keep counts 64-bit.

## Acceptance

- Extend tests/control.mm and tests/track-history.mm with one file shared across lanes, two separate primaries for the same path, deletion and reimport with the old allocation in history, undo/redo divergence and reset. Verify history archive bytes, pending conflict resolution and unchanged revision.
- Check direct and converted streams, waveform zoom with stable budgets, no double counting across repeated placements, and reclamation after dropping the last owner. Check command discovery in tests/cli.py.
- Run make test RELAY_NO_HOST=1, benchmark --streaming and time repeated resource queries at maximum lane density while counting callback deadlines and UI gaps.

Next, reserve peak staging bytes and descriptor headroom on loader workers before conversion, account for future warp and freeze renders by backing identity, and validate rollback on failure. Never evict published readers, delete user media or silently shorten undo to fit an estimated global cap.
