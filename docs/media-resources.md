# Project media resources

Run `./relay resources` or send `{"op":"resources"}` for a read-only snapshot. Discovery lists the command with no arguments, revision guard or async receipt. The snapshot reports `revision` and `hasPendingTake`. A pending MIDI take can have no associated audio assets.

## Ownership

The command counts each nonempty media allocation once, even when multiple tracks, recordings or edits retain it. Different allocations for the same path still count separately. Each field in `total` is the sum of the same field in four disjoint buckets.

| Bucket | Media counted |
|---|---|
| `live` | Current sampler primaries and region sources |
| `pendingOnly` | Media retained by an uncommitted take outside the live graph |
| `historyOnly` | Media retained by history outside the live graph and pending take |
| `clipboardOnly` | Media retained only by the project clipboard |

For example, deleting a track with a shared source moves only its private assets into `historyOnly`. Undo can move those back to `live` without increasing `total`. Read `undoArchiveBytes` and `redoArchiveBytes` separately for serialized history archives. Add these two fields to `total.memoryBudgetBytes` for the combined media and archive budget. The project’s existing `historyMediaBytes` includes shared assets and archives and would double-count them here.

## Fields in each bucket

| Field | Meaning |
|---|---|
| `assets` | Number of distinct media allocations |
| `pcmBytes` | Resident stereo PCM buffer capacity |
| `waveformBytes` | Waveform storage including reserved detail capacity |
| `cacheBytes` | Stream reader budget including potential pages |
| `memoryBudgetBytes` | Sum of PCM, waveform and cache bytes |
| `temporaryBytes` | Logical bytes in converted backing files, eight bytes per normalized stereo frame. Direct streams contribute zero. |
| `streamDescriptors` | Open stream reader and waveform handles, two per streamed asset |

These measurements describe capacity. Actual resident memory and allocated disk blocks can differ. The snapshot excludes user media files, active recording writers, loader staging, short-lived scratch buffers, operating system caches and plug-in internals.

## Implementation and validation

The control thread visits track primaries, each schedule’s source dictionary, pending take assets and history’s retained set in that order. A request-local set tracks allocation identity without owning those objects. The command avoids acquiring the render gate, scanning files or polling on the UI timer. The same footprint calculation feeds history retention.

Run `make test RELAY_NO_HOST=1` for sharing, history divergence, failed take placement and retry, direct and converted streams, waveform zoom and reset. Run `make build/benchmark` followed by `build/benchmark --resources` and `build/benchmark --streaming` for offline timing checks.

## Next milestone

Reserve peak staging bytes and descriptor headroom before conversion. Include warp and freeze renders by backing identity and test rollback after failure. Preserve published readers, user files and existing undo policy.
