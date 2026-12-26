# Relay desktop control, version 1

Use the running desktop from the active checkout. Run `./relay status` and `./relay commands` first. A running binary from before this change needs a future rebuild and relaunch to serve these commands. The client alone cannot upgrade the host. Never start a second host against a live session.

## First session for an external agent

Read [README.md](README.md) and [AGENTS.md](AGENTS.md). Run from the checkout
that owns the open desktop. Use the local CLI or `./relay request JSON`.
No model credentials or MCP server are required. Start with these read-only
checks. Stop on `no_host` and confirm the checkout and desktop session.

```sh
./relay status
./relay commands
./relay project
```

Treat the running host's `commands` array as the capability list. Inspect
`fields`, `requiresRevision`, `clipRevision`, `async`, `conditionalAsync` and
`uiActions` when present. A newer checkout may document commands the running
binary lacks. Check the [file protocol](#file-protocol) before implementing
a direct client. Never launch a second host to resolve a mismatch.

For a compact session inventory, run this from the same directory.

```python
import json, subprocess

def read(*args):
    return json.loads(subprocess.check_output(["./relay", *args], text=True))

api = read("commands")
project = read("project")
print("API", api["version"], len(api["commands"]), "commands")
print(project["path"], project["bpm"], "BPM", project["transport"]["transportMode"])
print("Unsaved", project["dirty"], "revision", project["revision"])
for track in project["tracks"]:
    print(track["id"], track["kind"], track["name"])
```

Before editing, verify the intended project, stable track ID and playback
state. Use `./relay track TRACK_ID` for one track. Query `./relay list`
before edits as described in AGENTS.md. It lists **selected AU parameters**.
“Select an instrument track first” is expected on a sampler. Leave the
producer's selection alone during discovery.

Protect the starting state. A named `./relay save SLOT` snapshot covers
the selected AU only. For project work, use [project-save-as](#desktop-commands)
with a fresh absolute path and wait for completion. This switches the
active project to the copy. Coordinate that switch with the producer.
Use the project revision for most edits and the clip revision for
`clip-set` and `clip-double`. Re-read after edits and verify audio separately.
A capture replaces the previous `recent.wav`.

## Request cycle

1. Run `./relay project` and retain its opaque `revision` and stable track IDs. Read `./relay track TRACK` for the current AU parameter catalog and values.
2. Send a change using that revision. For example, `./relay track-mix "$track" "$rev" '{"gain":0.35,"pan":-0.1}'`. Track edits return the current project. Use its new revision for the next change.
3. File commands and track creation return a receipt. Undo and redo also return one when restoring an AU track. Pass its `operation` to `./relay wait ID` or poll `./relay operation ID`. Check completion before relying on the new state. Re-read the project after completion and verify the intended values.
4. A conflict requires another read and a decision about how to reconcile changes. Blind retries can erase someone else's work. A successful state read verifies controls only. Audition and check a capture separately.

Here is a complete client example for adding an authorized local sample to a session you intend to edit. It saves a new file and leaves the previous project file intact. Run from the checkout with SAMPLE and NEW_PROJECT set in the environment. Use a fresh destination ending in .relayproject.

```python
import json, os, subprocess

def relay(*args):
    p = subprocess.run(["./relay", *args], capture_output=True, text=True)
    r = json.loads(p.stdout)
    if p.returncode:
        raise RuntimeError(r)
    return r

def complete(*args):
    ticket = relay(*args)
    return relay("wait", ticket["operation"])

state = relay("project")
added = complete("track-add", state["revision"], "sample", os.environ["SAMPLE"])
track = added["selected"]
state = relay("sampler-set", track, added["revision"], '{"divisions":16,"choke":true}')
state = relay("track-rename", track, state["revision"], "Chops")
saved = complete("project-save-as", state["revision"], os.environ["NEW_PROJECT"])
assert relay("track", track)["name"] == "Chops"
print(saved["path"])
```

## External control attribution

Desktop clients can label requests with a short, public identifier. Check for `client` in `./relay commands` before opting in. Unlabelled commands work as before.

```sh
./relay --client arranger-1 ui fit
RELAY_CLIENT=mixer.2 ./relay ui pan --tick 960 --duration 400
./relay control-state
```

The JSON equivalent is an optional top-level field, for example `{"op":"ui","action":"fit","client":"arranger-1"}`. Use 1–48 ASCII letters, digits, underscores, dots or hyphens, starting with a letter or digit. Discovery publishes the pattern in `commands.client.pattern`. The command-line option overrides `RELAY_CLIENT`. A raw `request` containing a different ID is rejected. Patches cannot override the ID. Labels are self-reported and confer no permissions or edit locks. Never include secrets.

`control-state` returns `{"last":null}` until the desktop accepts an external action. Subsequent reads return a single in-memory record, for example

```json
{"last":{"client":"arranger-1","command":"ui","action":"fit","acceptedAtMs":1798128000000,"status":"succeeded"}}
```

- `acceptedAtMs` is Unix time in milliseconds. `client` is null for unnamed actions. Only `ui` includes `action`.
- Reads, polling, rejected requests and local UI edits leave this record alone. It spans project changes and resets on relaunch. Diagnostics shows the last client and action. Hover over the value for status.
- File and animated UI actions include an `operation` token. Their receipts preserve the originating client when supplied, even if another client polls. Status follows the receipt (`pending`, `succeeded`, `failed` or `cancelled`), or `expired` if evicted. Completion never replaces a newer action. Use `wait` or `operation` with your own token for reliable completion checks.
- Synchronous success means the command returned successfully. The record provides no connection, audio or identity verification. It contains no paths, request payloads or project state.

## Desktop diagnostics

`./relay status` reports `uiStages` for main-thread work since launch. `workerStages` reports the latest completed media preparation separately, including AU setup and restore. It resets on each import and is excluded from UI gap attribution. Each observed stage has `count`, `lastMs`, `maxMs` and `totalMs`. Stages cover AU instantiation, initialization, catalog, state restore and snapshot, detailed parameter queries, editor creation, disposal, track-list refresh and lane draws. A stage includes failed attempts. `loadMs.refreshToFirstLanePaint` gives elapsed milliseconds from the latest track-list refresh to the first completed arrangement lane draw, or zero while pending.

`recentTimelineGaps` retains the last eight visible display intervals above 50 ms. Each record's `stageMs` groups the measured work that completed during that interval. Nested timings may overlap. An empty object means no measured stage completed in that gap. It cannot rule out uninstrumented work, an open modal loop or a scheduling delay.

## Desktop commands

Prefix each entry with `./relay`. TRACK is an ID, REV a project revision, CLIP_REV a separate clip revision. JSON arguments accept an inline object, a filename or `-` for stdin. The CLI resolves paths relative to the caller. Direct JSON requests use absolute paths.

| Command | Wire fields after op | Effect |
|---|---|---|
| commands | none | Supported operations, revision requirements, fields and async names |
| resources | none | [Unique media budgets](docs/media-resources.md) for live tracks, pending audio and history, with revision and archive sizes |
| project | none | Document version, revision, path, dirty, needsSave, selected, bpm, ppq, rate, transport and ordered tracks |
| track TRACK | track | Single row with project revision and detailed AU parameters if present |
| project-undo REV | revision | Undo one edit. Returns the project or an AU restore receipt |
| project-redo REV | revision | Reapply one edit. Returns the project or an AU restore receipt |
| project-new REV [--discard] | revision, optional discard | Create untitled session |
| project-open REV PATH [--discard] | revision, path, optional discard | Stage a trusted project and samples, then replace the graph |
| project-save REV | revision | Save to the current path if its previous contents still match |
| project-save-as REV PATH | revision, path | Create a new file exclusively and adopt its path |
| operation ID | operation | Read one receipt |
| wait ID | client polls operation | Wait for success or failure |
| track-add REV sample PATH | revision, kind, source | Load WAV, AIFF or CAF, up to two minutes, at the device rate |
| track-add REV instrument NAME | revision, kind, source | Load an installed AUv2 music device by component basename, e.g. Serum2 |
| track-remove TRACK REV | track, revision | Remove a track including its unsaved state |
| track-rename TRACK REV NAME | track, revision, name | Nonblank display name |
| track-move TRACK REV INDEX | track, revision, index | Move to zero-based final position, retaining object identity and selection |
| send-set TRACK REV JSON | track, revision, target, gain | Set a post-fader send to a return. Zero removes this send. |
| track-arm TRACK REV JSON | track, revision, armed, optional additive | Arm and focus one MIDI destination. Use `{"armed":true,"additive":true}` to keep other tracks armed. Disarm with `{"armed":false}`. |
| track-mix TRACK REV JSON | track, revision and patch fields | Set one or more of gain (linear 0–1), pan (−1–1), mute, solo and loop (booleans). The legacy `loop` flag toggles one pass of the full sampler source from frame zero. Enabling it starts transport |
| sampler-set TRACK REV JSON | track, revision and patch fields | Set cuts or divisions, rootKey and/or choke |
| sampler-preview TRACK REV SLICE | track, revision, slice | Queue a zero-based slice audition. Rapid pending requests coalesce |
| request JSON | complete request excluding key | Send raw JSON through the same client locking and error handling |

A patch is flat on the wire. `{"op":"sampler-set","track":"…","revision":"…","cuts":[0,0.25,0.6,1],"rootKey":48,"choke":true}` sets three regions. Cuts increase strictly from 0 to 1 and each region needs a sample frame. Use divisions from 1 to 32 for equal regions. Mapping is contiguous by slice from rootKey, within MIDI keys 0–127. Choke applies to that sampler. Loop controls the full source independently of its clip. Muting does not stop transport.

Project rows include ID, index, kind, name, source, gain, pan, mute, solo, clip and clipRevision, peak and MIDI, render and trigger counters. Samplers add decoded frame count, loop, cuts, mapping, rootKey, choke, cursor, active voices and mask, triggers, lastKey and lastSlice (zero-based, −1 before a trigger). The legacy status sampler uses a one-based lastSlice. Instruments include override values, editor visibility and parameter count. The single-track response reads each exposed parameter with metadata, current value or read error. Opaque AU binary state is preserved in project files and snapshots. Project files reference sample paths and installed plug-ins. Keep those sources available. Limit 32 tracks.

## Returns and compensation

Create a stereo return with `./relay return-add REV NAME`. Read the new track ID from the returned project's `selected` field. Returns count toward the 32-track limit and have their own mixer, inserts and history. They have no sample, MIDI input or sequencer. The track's `sends` object maps return IDs to post-fader gains. Disconnect all incoming sends before deleting a return. Cyclic graphs are rejected.

The project reports `latencyFrames` in output frames. The path includes the source instrument and each insert in series. Tracks report `sourceLatencyFrames` and `sourceLatencyChanged`. While a source latency update awaits publication, the instrument continues processing MIDI but its output is silenced. Compensation aligns dry, bypassed and processed paths at mix points. The cumulative delay limit is 96,000 frames per path. When an effect changes latency it temporarily uses the aligned dry path while Relay prepares and publishes a new plan. The insert reports `latencyChanged` until publication succeeds. This does not change history or the project revision.

## Stereo insert effects

Use `./relay effects` to list installed AUv2 effect candidates. Availability depends on the component accepting Relay's stereo format. Instrument and sample tracks share one ordered list of up to 32 inserts. The first insert receives the source signal. Track gain, pan, mute and solo apply after the last insert. A bypassed effect keeps processing to preserve timing, with a 64-frame transition to dry.

| CLI | Behavior |
| --- | --- |
| `effects` | Return the catalog. Each item has name and numeric type, subtype and manufacturer. |
| `device TRACK DEVICE` | Read one insert by stable ID, including parameter catalog, bypass, reported latency, tail and render errors. |
| `device TRACK DEVICE PATCH` | With `{"id":0}`, query one parameter by its numeric ID. |
| `device-edit TRACK REV PATCH` | Edit a device. Supply one action below and the current project revision. No change of track selection is required. |

- To add, take the four fields from a catalog item and add `"action":"add"`. An optional zero-based `index` defaults to the end. Wait for the operation receipt, then read the track's `inserts` for the assigned device ID. Preparation failure leaves the original chain active.
- For subsequent actions include `"device":"DEVICE_ID"` in the patch. Use `"action":"move"` with `index`, `"action":"bypass"` with a boolean `bypass`, `"action":"set"` with parameter `id` and numeric `value`, or `"action":"remove"`. Use `"action":"editor"` to open the plug-in window.
- Track and project readback include ordered insert summaries. Device IDs survive reorder, undo, track restoration and reopen. Insert edits and explicit parameter changes use shared history. Restoring a removed insert or a track with inserts can return an asynchronous operation. Check for an operation ID and wait before issuing dependent edits.
- Projects containing inserts use version 5. Native editor changes are captured on save and removal. Keep the plug-ins installed. Opening fails safely if a required component is unavailable. As with instruments, an active effect can require a save prompt even if the dirty indicator is clear.

## Post-fader sends

Right-click a track name and choose **Sends → New Return Track…**. On the source track choose **Sends**, the return, then a percentage or **Custom…**. The Devices panel opens the same menu with **Sends…**. The menu shows the current send level for each return. **Off** disconnects the send.

For agents, `./relay send-set "$source" "$revision" '{"target":"return-id","gain":0.25}'` sets a 25% send. Use stable track IDs from `project`. The linear gain must be between 0 and 1. The source still feeds the master. Its sends follow the track mix. Multiple sends can be active at once and a return may send to another return. Relay rejects feedback cycles before changing playback or history.

Read the source track’s `sends` map by destination ID. Missing entries are off. Each changed level adds one `send` undo step. Repeating the current value leaves the revision unchanged.

## Multitrack time ranges

Use stable track IDs from `project` and absolute integer ticks (960 per quarter note). A selection includes its start and excludes its end. Selecting a range cues Play without writing the project or undo history.

| CLI | Behavior |
| --- | --- |
| `range-state` | Read revision and rangeSelection (null when absent). Also available from project and ui state. |
| `selection-set REV PATCH` | Read `range-state.selection` and include its `selectionId`. Set `track` and `tick` for insertion, `all:true` for all placed clips, or `clips:[{"track":"…","lane":"audio","id":"…"}]` for a set of audio and/or midi placements. An empty array clears it. |
| `arrangement-edit REV PATCH` | Include the current `selection.selectionId` and `action` of `copy`, `cut`, `paste`, `delete`, `move`, `duplicate`, `split` or `new-midi`. Paste also requires the latest `clipboardId` returned by copy/cut or range-state. Move requires destination `track` and `tick`. The same pair overrides paste at the insertion point or duplicate at the end. |
| `range-select REV PATCH` | Supply `{"tracks":["track-id"],"startTick":0,"endTick":3840,"gridTicks":240}`. Both ends snap to the optional grid, default 0 for exact timing. |
| `range-preview REV PATCH` | Supply `{"selectionId":"…","destinationTick":3840}`. Destination defaults to the selection end. Returns destination bounds and proposed copy IDs keyed by track. |
| `range-duplicate REV PATCH` | Same patch as preview. Commit all selected lanes together, return the copy IDs and select the destination with a fresh token. |
| `loop-set REV PATCH` | Supply `{"loopId":"…","enabled":true,"startTick":3840,"endTick":7680}` with the latest `loopBrace.id`. Omit both ticks to toggle without changing bounds. The cursor and playback state stay put. |
| `range-loop REV PATCH` | Supply `{"enabled":true,"selectionId":"…"}` to start audition from the selection. Use false with the active `auditionLoop.selectionId` to release it without stopping. |
| `range-clear REV SELECTION_ID` | Release the current time selection. |

Read the returned `rangeSelection.selectionId` after selecting. Preview, duplicate and clear compare both the document revision and this token because a gesture can replace the selection without editing the project. On conflict, read state again before deciding whether to retry.

The in-memory clipboard belongs to one project session and clears on New or Open. A cut, move or delete leaves empty space. Audio slices retain their original source window and phase. Partial MIDI slices retrigger a held note at the cut and shorten its gate at the far boundary. Splits use the insertion point or both range edges. Insert MIDI takes one selected track and the selected duration, defaulting to one bar at insertion. Collisions, incompatible destinations, missing rows and invalid clip limits reject the batch before publication. These operations apply to placed clips, excluding automation and unplaced sampler sources.

The legacy `range-preview` and `range-duplicate` pair preserves gaps, trims intersecting audio to the selection and requires whole placed MIDI clips. The destination must be empty across the selected lanes, including gaps. When the selected time or destination intersects a full sampler source, convert it to a region first. Later ranges remain editable with Source on. One project undo reverses the entire copy. The selection itself remains independent of undo.

The desktop transport owns a single loop brace shared by playback and recording. Read `loopBrace` in `range-state`, `status`, `project` or `ui state`. Its `id` changes on brace edits, independently of the project revision. `auditionLoop` is the active brace or null when disabled. Project open and New reset the brace to one disabled bar at zero. Stop, edits and selection changes preserve it. Tempo changes preserve the ticks unless the new loop would be shorter than 4096 output frames, in which case looping turns off. Seeking past the end permits linear playback. Loop boundaries have no automatic crossfade or reconstruction of MIDI notes held from before the loop. Headless export ignores the brace and rejects playback controls.

## Arrangement history

The Edit menu and control channel share up to 32 actions across both directions. Each committed region or color batch, file placement, MIDI lane or piano roll edit contributes one step. This includes `clip-set` and `clip-double`. Mixer edits (including source playback), sampler mappings and choke, track creation, removal, renaming and reordering also participate. A fader drag contributes one step while each update advances the revision. Replaying source state leaves transport alone. The sampler Undo button only replays the latest step if it belongs to that sampler. Changing tempo, including replay, stops and rewinds playback and releases audition. Repeating the current tempo is a no-op.

A desktop AU `set` records one parameter step if readback or explicit override membership changed. Repeating the same explicit value adds no step. Replay targets the original track even if focus has moved. If the plug-in reports a different current value, replay returns `conflict` and leaves the cursor in place. Check the live value before retrying. A `rollback_failed` error means Relay could not verify recovery after a rejected write. Inspect the instrument before proceeding.

Native editor gestures and entire preset recalls are outside history. Successful snapshot `restore` clears redo and invalidates obsolete parameter steps for that instrument. Unrelated undo steps survive.

Read `historyMediaBytes` and `historyMediaLimit` for the shared retention budget (256 MiB). It counts each retained primary or region asset’s PCM and waveform buffers once across both directions, including assets shared with live tracks. It also counts serialized AU track archives. Other metadata, live plug-ins and the rest of the project are outside this budget. Crossing either limit evicts the farthest actions on the growing side. If one action alone exceeds the budget it still takes effect, but the path back through it is discarded.

1. Read `./relay project`. Inspect `undoDepth`, `redoDepth`, `undoKind` and `redoKind`. Kinds are `regions`, `midi`, `colors`, `mix`, `sampler`, `rename`, `move`, `range`, `tempo`, `track`, `parameter`, `insert`, `send` or null for an empty direction. `regionUndoDepth` remains an alias for the shared undo depth.
2. Run `./relay project-undo "$revision"` or send `{"op":"project-undo","revision":"…"}`. To redo, use `./relay project-redo "$new_revision"` with the revision returned by undo. Every successful replay advances the revision exactly once.
3. Check for an `operation` field. Restoring a removed AU or redoing an instrument addition prepares a new instance on a worker. Call `./relay wait ID` with the receipt’s operation ID. On success, read `./relay project` again. Discovery lists these two commands under `conditionalAsync`. An unavailable plug-in or failed state restore leaves the project and history cursor untouched.
4. Inspect the returned project. `undoClient` and `redoClient` are the original self-reported client labels for the next step in each direction, null when absent. `control-state` identifies the most recent external action, which can be a different client replaying that step.

`regions-undo`, `midi-undo` and `colors-undo` require the latest action to match. A mismatch or empty direction returns `empty_history`. Validation failures, stale revisions and busy gates leave the document and both stacks intact. Re-read before deciding whether to retry.

A new document edit clears redo. Unrelated settings survive replay. Only project replacement resets history. Restoring a track recovers its stable ID, position, selection, sampler mapping or instrument state, mixer and clips. It gets a fresh MIDI endpoint. Editor windows and held notes are transient. Selection, view navigation, playback and saving preserve redo. Returning to the saved history position clears the dirty flag when there have been no unrelated document edits. Selection and AU safeguards may still require a save prompt.

History is session-local. Shared decoded assets stay available for both directions without copying PCM or rereading files. Keep the original media available for reopening saved projects.

## Existing interface

| Command | Wire fields | Behavior |
|---|---|---|
| status, tracks | none | Transport, selected track, audio, MIDI, diagnostics and abbreviated rows |
| select TRACK | track | Focus a track and route keyboard input to it |
| seek TICK | tick | Jump to an absolute integer tick (960 PPQ, zero-based) without changing play/pause/stop mode. For example, `./relay seek 15360` cues bar 5. Returns status. Stop resets to zero. |
| play, pause, stop, panic | none | Start from the selected clip or current cursor, pause, rewind or release notes and sustain |
| tempo BPM | bpm | Integer 30–300, stops and rewinds. Wait for the operation when [warped audio](#audio-warping) follows a tempo change. |
| clip TRACK | track | Clip object, separate revision, PPQ and trigger info |
| clip-set TRACK CLIP_REV JSON | track, revision, clip | Replace the entire MIDI lane using the clip revision |
| midi-edit TRACK REV PATCH | track, revision, patch | Edit a placement using the project revision |
| midi-undo REV | revision | Undo the latest arrangement edit if undoKind is midi |
| clip-double TRACK CLIP_REV | track, revision | Duplicate the existing clip within limits |
| list [filter] | none | Selected AU catalog, optional local substring filter |
| get ID, set ID VALUE | id, value for set | Read or edit an exposed AU parameter in its native range |
| save SLOT, restore SLOT | slot | Selected AU snapshot, alphanumeric name up to 14 characters on desktop |
| capture SECONDS | seconds | Write up to 28 seconds of recent live master audio to .local/session/recent.wav, replacing the previous capture |
| quit | none | Ask Relay to close. Unsaved changes may prompt |
| plugins | client only | List installed system component basenames |
| open NAME, offline NAME, probe NAME | client only | Standalone host or probe commands. Use project-open for desktop projects. Do not run these during a live session |
| --help | client only | Print all CLI signatures |

A clip contains bars (1–16), boolean enabled, loop set to false, and notes (up to 256). Each note contains integer tick, duration, key and velocity. Ticks start at zero with 960 per quarter and four quarters per bar. Duration must be positive, keys 0–127, velocities 1–127. Keep notes inside the clip and avoid same-key overlap. See the [sequencer notes](README.md#timeline-and-sequencer).

## Safety and concurrency

New mutations require a process-scoped revision. UI edits, selection changes, saves and document replacements advance it. Playback and metering do not. Existing clip commands use their own per-track token. Other existing commands still work without a token. Raw requests for those commands can include the project revision. For selected-AU operations, also include track to reject an unexpected focus change. Snapshot before parameter edits. Native plug-in editors can change state without informing Relay, so projects with AUs may report needsSave even immediately after saving. Confirm the saved state before using explicit discard. New and Open reject unsaved work unless discard is true. Save As refuses existing destinations. Save compares the current file with the original bytes and checks identity and change time before replacement.

Relay holds an exclusive advisory lock on the open project file. A second session opening the same file, even via a hard link or symlink, receives `project_in_use`. For simultaneous work, give each session a separate project copy. Successful New, Open, Save As, region import or process exit releases the previous file. A failed operation keeps the current project protected. Save locks the replacement before publishing it. External editors and older Relay builds can ignore these locks, so avoid simultaneous writes with those programs.

Audio output and document edits have independent status. If Core Audio fails to stop before a graph edit, the edit fails without changing the revision or save path. If output fails to restart after publication, the edit remains committed. Use its returned revision and path. Both `status` and `project` then report `audio: false` and a nonzero `audioRestartError` (Core Audio OSStatus). Completed operation receipts also include this code while recovery is pending. Saving remains available. Capture is disabled until output recovers. Press Play or send `play` to retry, then check for `audio: true` and `audioRestartError: 0`. Repeating the committed edit is unnecessary.

One asynchronous operation runs at a time. A pending receipt contains operation, command and status. Completion adds revision and either selected and path on success or code and error on failure. Status is pending, succeeded or failed. The last 64 receipts live in memory until process exit. Project and sample decoding run on workers. Graph publication, UI changes and AU instantiation and snapshots use the control thread. A slow third-party AU can delay polling. No automatic cancellation or rollback of external plug-in behavior is available.

## File protocol

Use the checkout's .local/session or the client's RELAY_HOME for fixtures. Hold an exclusive advisory lock on client.lock for the exchange. The running process owns host.lock. Write a single JSON object with a unique string key and an op to a temporary sibling, then atomically rename it to request.json. Relay consumes the file and writes response.json atomically. Match key before reading result. Release client.lock between polls. The following exchange submits a save and then checks its receipt.

```json
{"key":"unique-client-request-id","op":"project-save-as","revision":"session-token","path":"/absolute/new.relayproject"}
```
```json
{"key":"unique-client-request-id","result":{"operation":"job-id","command":"project-save-as","status":"pending"}}
```
```json
{"key":"another-unique-id","op":"operation","operation":"job-id"}
```

The CLI prints result and exits nonzero on errors. Failures have string error and code. Common codes include invalid_request, unknown_command, not_found, conflict, busy, unsaved, exists, file_changed, io and request_failed. Client errors include invalid_arguments, no_host, timeout, io_error and build_failed. A timeout does not cancel an accepted action. Read back state before retrying.

Run `make test RELAY_NO_HOST=1` for the Rust-backed desktop integration suite and isolated CLI fixtures without starting a second host. With Relay closed, omit `RELAY_NO_HOST=1` to include the standalone AU restart checks.

## Presentation

Run `./relay ui --help` or inspect `commands.uiActions` for allowed fields.
For JSON use `{"op":"ui","action":"zoom","tick":15360,"span":15360,"track":"Two Step","align":"center"}`.
Every action accepts an optional project revision (`--revision REV`). A stale revision fails before navigation.
Use stable track IDs or exact, unique names. Reveal scrolls without routing MIDI. Use the existing
`select TRACK_ID` separately to change the keyboard destination and project selection.

| CLI after `./relay ui` | Effect |
|---|---|
| `state` | Read the view, current selection, revision, waveform frame range, track bounds, visibility and AU window visibility |
| `grid --step 240 --triplet off --snap on --adaptive off` | Configure the arrangement grid. Omitted fields retain their settings. Setting a step selects fixed spacing unless adaptive is explicitly on. |
| `reveal TRACK --align center` | Scroll vertically. Choose top, center (default) or bottom, clamped at document edges |
| `zoom --bars 5:9` | Show bars 5 through 8. Start is one-based and end exclusive. JSON takes zero-based tick and span in ticks |
| `pan --tick 3840` | Put the start of bar 2 at the left edge at the current scale |
| `fit` | Fit one pass through the longest loop or populated clip |
| `follow on` or `follow off` | Center the playhead when possible. Manual timeline navigation, zoom, pan and fit release follow |
| `editor sampler`, `editor sequencer`, `editor devices`, `editor closed` | Use the current selection. Closing expands the arrangement |
| `waveform full`, `waveform slice`, `waveform attack` | Use the sampler’s existing zoom presets on the focused slice |
| `waveform range --start 1200 --count 4800` | Show an explicit decoded frame range in the visible sampler |
| `plugin open --track TRACK`, `plugin close --track TRACK` | Show or hide the instrument window without selecting its track. Third-party editor creation can block AppKit |

The `grid` object in `ui state` returns `step` (fixed straight ticks), booleans `snap`, `adaptive`, `triplet` and the resolved `gridTicks` at this zoom, even if snapping is off. Use `{"op":"ui","action":"grid","step":240,"triplet":true}` for sixteenth-note triplets (160 ticks). Valid steps are 30 ticks doubled up to 61440 ticks. The piano roll keeps its own grid. Programmatic arrangement edits retain exact positions unless explicitly given `gridTicks`.

Zoom and pan also accept `--track TRACK --align top` to combine horizontal and vertical navigation.
All coordinates use AppKit points. Rectangles are [x,y,width,height]. Window uses screen coordinates
(bottom left), arrangement and track frames use content coordinates (top left). Visible includes partial
rows. Tick and span refer to the horizontal viewport, not the transport. Times use 960 PPQ in 4/4.
Presentation is local to this host session and never serialized in the project.

### Interruptible transitions

```sh
./relay ui zoom --bars 5:9 --track 'Two Step' --align center --duration 450
./relay ui reveal Mallets --align bottom --beats 2 --ease linear
./relay ui waveform range --start 0 --count 12000 --duration 300
./relay ui cancel
```

Fit, pan, reveal, zoom and waveform take optional `duration` (0–30000 milliseconds,
default 0) **or** `beats` (1/64–64 beats), and `ease` (smooth or linear).
Wall time advances independently of playback. Beats require playback and use the
displayed transport frame and tempo at request time. Pause holds the transition.
Stop or rewind cancels it. AppKit samples progress on display callbacks, so
presentation timing is unsuitable for audio scheduling.

Immediate navigation returns UI state. Timed navigation returns a pending operation.
Use `./relay wait ID` before sending the next sequential command. `operation ID`
reports pending, succeeded or cancelled. Cancellation returns a nonzero CLI exit.
The last 64 completed visual receipts are separate from project operations.
`ui state` includes the active operation IDs in `motions`. A second arrangement
command supersedes the first. Combine a track and time range in one zoom request
for simultaneous movement. Sampler framing and mixer strips can run concurrently.
Manual interaction takes over, and `ui cancel` ends animations and follow.
Rebuilding the track list clears active transitions.

An ordinary revision-checked `track-mix` patch can also include the same timing
fields, e.g. `{"gain":0.6,"pan":0.2,"duration":350}`. The actual change and
numeric readouts are immediate. Only the on-screen knob position interpolates,
and only for controls already created. Cancelling snaps the knob to its real
value. The response remains project state. This does not perform audio automation.

`status.uiStages.motion` measures display-callback interpolation and view updates.
Lane drawing is reported by the separate `lanePaint` stage. Neither metric is a
measurement of physical display scanout.

## Audio regions

Use `./relay project` for the revision, arrangement, track IDs, region selection
and undo depth. `./relay track TRACK` also returns the sampler's arrangement
and regions. A null region list means ordinary sampler mode. An empty list
means a silent arrangement lane. Live chops and note clips remain additive.
A region's optional absolute `source` path overrides the track source for
that region alone. Omitted `source` uses the track's sampler file. Offsets are
relative to the referenced file. IDs are stable within a track. Tracks with
additional media report `regionSourceFrames` keyed by absolute path, in device
frames. Decode failures for these sources return `media_error` and the path.

```sh
./relay regions-import "$rev" "/absolute/path/arrangement.json"
./relay wait "$operation"
./relay project
# Use the latest revision for every write. Substitute your own track/region IDs.
./relay regions-place drums "$rev" "/absolute/path/second.wav" '{"startFrame":88200,"sourceOffsetFrames":100,"lengthFrames":22050}'
./relay wait "$operation"
./relay project
./relay regions-edit "$rev" '{"gridTicks":240,"edits":[{"track":"drums","action":"split","region":"verse","atFrame":44100,"id":"tail"},{"track":"drums","action":"move","region":"tail","startFrame":88200}]}'
./relay regions-undo "$new_revision"
./relay project-save-as "$latest_revision" "/absolute/path/New.relayproject"
```

The wire operations use the same names. Import accepts `revision`, `path`
and optional boolean `discard` (CLI `--discard`). It uses the project-open
unsaved guard and asynchronous receipt. Successful import creates an unsaved
project with no save target. Decode, validation or revision failure leaves the
prior graph in place. Only explicit `source` paths are decoded. Sibling cut
files in `file` fields are ignored. The JSON object requires integer bpm (30–300), ppq (960),
sampleRate (8000–192000), loopFrames, loopTicks, and 1–32 tracks. Each track
has id, name, source, gain (0–1), pan (−1 to 1), boolean mute and solo, and
an ordered regions array. Each entry has startFrame, lengthFrames,
sourceOffsetFrames, startTick, durationTicks and optional id, name and source.
Both boundaries must match the rounded absolute tick positions.

`regions-place TRACK REVISION PATH PATCH` returns an asynchronous operation.
On the wire send `track`, `revision`, absolute `path` and `startFrame`.
Optional fields are `sourceOffsetFrames` (default 0), `lengthFrames`, `id`
and `name`. Coordinates use the arrangement sample rate. The first placement establishes the project clock at the device rate.
Omit length to use the rest of the file up to the next region or capacity limit.
Explicit lengths must fit. This switches off source playback, preserves
sampler mapping and live MIDI routing, and adds one undoable edit. Re-read
the project after completion. Missing files, overlaps, invalid offsets and
stale revisions leave the arrangement untouched.

`regions-place-new REVISION PATH PATCH` creates an audio track and places a file on it in a single undoable operation, like dropping a Finder file below the last track. Supply the same placement fields as `regions-place`, omitting `track`. The optional `name` sets both the track and clip name. Wait for the asynchronous receipt and read `selected` for the new track ID. Failure leaves no empty track or changed project clock.

Projects store extra paths starting in version 4. Use `audio-add` then
`regions-place` with an absolute path for files up to one hour. Version 8 stores only the audio clock in the arrangement header. Older projects and interchange files open with one authored pass. A previous loop end never prevents placing later material. The one-hour capacity is independent of the song length. Interchange stems
over two minutes import as audio lanes. Playable sampler instruments stay
resident and retain their two-minute limit.

Additional sources share media by exact path. Files up to 30 seconds stay
resident. Longer files use a bounded page cache (16 × 8,192 stereo frames,
1 MiB per reader). Compatible native-rate stereo float WAV and RF64 files
stream directly. Other formats or rates may require temporary disk space
for the entire converted stereo float file. The loader scans the audio
for a bounded waveform overview and fetches fine detail asynchronously.
Undo and redo can retain readers, overview data and temporary files.

Track readback exposes `regionSourceFrames` and `streams` keyed by source path.
Each streamed entry reports `direct`, `cacheBytes`, `waveformBytes`, `misses`
and `failed`. Status reports `streamPrimingBlocks`. Cold starts and seeks
can hold the transport for up to 250 ms while pages arrive. During playback
missing data produces silence and increments the miss counter. The render
callback never waits on disk. When the device rate differs,
converted EOF can round one frame short. The renderer preserves the source
start and fills fractional boundary shortages with silence.

`regions-edit` takes `revision` and the patch fields at the top level.
Supply 1–4096 operations in `edits`. An old client may include a valid `loopFrames` with edits. It has no playback or placement effect.
Each takes `track`, `action` and, except for add and detach, `region`.
Optional `gridTicks` snaps supplied timeline positions to the nearest
musical grid, default zero. Lengths and offsets are never snapped.

| action | additional fields |
| --- | --- |
| add | startFrame, lengthFrames, optional sourceOffsetFrames (default 0), name, id and source (already loaded on this lane, use `regions-place` for new media) |
| move | startFrame |
| repeat | enabled (boolean). When enabling, optionally set lengthFrames to the desired placement length. When disabling, keep the remainder of the current source pass. |
| trim | startFrame and/or exclusive endFrame, preserving source alignment |
| split | atFrame inside region, optional id for right side |
| duplicate | startFrame and optional new id |
| rename | name |
| delete | none |
| detach | clears the lane and returns to sampler mode with Source off |

Final placements must be non-overlapping, within one hour and inside the
source, with at most 4096 regions per track. A batch commits once or fails
as a whole. The reply is updated project state including generated IDs.
`regions-undo` takes only the current revision. See [arrangement history](#arrangement-history) for replay and retention. A conflict requires
a fresh read. A busy audio boundary can be retried after checking state.

All saved coordinates use `arrangement.sampleRate`. Tempo changes move the
beat grid and note playback while audio timing stays fixed in seconds.
Relay converts the stem to device rate when loading and rounds absolute
placement boundaries and offsets once per schedule. A one-frame rounding
difference at EOF may shift the read one device frame earlier. Intervals
that collapse to zero frames are rejected. No warp, fade or crossfade is
applied. Audio regions play once at their absolute positions.

Use `./relay ui region --track TRACK --region ID --revision REV` to select a
region without changing MIDI focus or interrupting playback. Subsequent
`play` commands start at the selected region, including
after pause and stop. A successful `seek` takes precedence until the next
selection. Omit both target flags to
clear the selection. The JSON action is `{"op":"ui","action":"region","track":"TRACK","region":"ID","revision":"REV"}`.
Selection is presentation state. It does not advance the project revision.
Use `ui reveal` or `ui zoom` separately to move the viewport.

### Arrangement colors

`./relay colors` returns the native 10-column swatch grid in row order. Any
six-digit sRGB hex value is valid. For example, replace the IDs and revision
with values from `./relay project`.

```sh
./relay colors-set "$revision" '{"edits":[{"track":"t0","color":"#A2C2D8"},{"track":"t0","region":"r1","color":"#81C8C1"},{"track":"t1","clip":true,"color":null}]}'
./relay colors-undo "$new_revision"
```

The wire operation takes `revision` and `edits` at the top level. Send 1–4096
edits per atomic batch. Target a track by default, a single audio region by ID,
or the repeating source / sequencer clip with `clip:true`. Null restores
automatic track color or inheritance. The track readback includes `color`,
`effectiveColor` (resolved track), and `clipColor`. A region's optional `color`
overrides the track. The project stores overrides independently of appearance.
Region, MIDI and color edits share the 32-entry arrangement history. Check `undoKind`
before issuing `regions-undo` or `colors-undo` with the latest revision.
`regionUndoDepth` counts the shared history. A mismatched undo is rejected.

## Audio warping

Use `region-warp TRACK REVISION PATCH` on a placed audio region. The JSON
operation is `region-warp`. Pass `track`, `revision` and the patch fields at the
top level. Wait for the returned operation, then read the track and use
the new revision for the next command. Each successful edit is one undo step.

```sh
./relay region-warp drums "$rev" '{"region":"break","bars":4,"mode":"beats"}'
./relay region-warp drums "$rev" '{"region":"break","bpm":134.5,"mode":"stretch"}'
./relay region-warp drums "$rev" '{"region":"break","markers":[{"sourceFrame":0,"tick":0},{"sourceFrame":21000,"tick":960},{"sourceFrame":44100,"tick":1920}]}'
./relay region-warp drums "$rev" '{"region":"break","enabled":false}'
```

These are independent examples. `region` is the region ID. Use at most one
timing input. `bars` fits a whole number of 4/4 bars. `bpm` specifies the
original tempo (20–999) and rounds the musical duration to a tick. Either
replaces interior markers. `markers` replaces all anchors with 2–4096 pairs
including both ends. The example assumes a source span of 44,100 frames.
Source coordinates are relative to the original span at the arrangement
sample rate. Tick coordinates are clip-local at 960 PPQ. Both start at
zero and increase strictly. The final source coordinate equals the span
length. Each interval supports a duration ratio between 1/16 and 16.

With no timing input, an existing map is preserved. First enable estimates
the nearest power-of-two beat count at the current tempo. Use explicit bars
or source BPM when that estimate is wrong. Modes are `beats` (default,
transient-aware), `stretch` (continuous pitch-preserving) and `re-pitch`
(speed changes pitch). Disable with `enabled:false` alone to recover the
original timing of the visible span. Tempo changes rescale warped regions. Overlaps and edits exceeding the arrangement capacity are rejected. Make room before lengthening a clip.

Warped projects use version 7. Each region keeps its original source path
or primary sample reference. Its `warp` dictionary stores the render ID,
mode, original sourceOffsetFrames and sourceFrames, markers, ticks and
renderFrames. Region-level offsets and lengths address the rendered result.
Splits and trims share a render. Derived media is rebuilt from the original
on reopen. Stream diagnostics key warped media by `warp:<id>`.

In projects with warped regions a tempo change returns an asynchronous
operation when BPM changes. It rebuilds affected media off-thread and commits
tempo, placements and schedules together. Pass the current revision through
the JSON channel to guard against stale requests. Unwarped regions retain
their timing in seconds. Playback, waveform display and resource accounting
use the same prepared audio. The source file must remain accessible.

## MIDI placements

Read `./relay project` for the project revision and `./relay clip TRACK` for the full lane and its separate clip revision. For example, on an empty track, use `./relay midi-edit TRACK REV '{"action":"add","startTick":0,"name":"Intro"}'`. Read back the new revision and generated ID before editing again. Pass JSON, a file or stdin as with other patches.

| action | Required fields | Optional fields |
| --- | --- | --- |
| arrange | Populated legacy clip | Converts it to ID `original` at tick zero |
| add | startTick | id, name, bars, durationTicks, enabled, notes |
| move | id, startTick | |
| duplicate | id, startTick | newId, name |
| update | id | name, bars, durationTicks, enabled, notes (replaces all local notes) |
| delete | id | |
| lane | At least one of bars, enabled | loop (false only) |

MIDI lanes are linear. For `clip-set`, supply `loop:false`. Set the optional placement field `durationTicks` to a positive integer up to 4,500 bars. A short placement trims playback without removing source notes. A longer placement repeats the source up to its exclusive end and clips the last note there. For example, `{"action":"update","id":"phrase","durationTicks":15360}` plays a one-bar phrase for four bars. Send `durationTicks:null` with `update` to restore the default source length. The compiled expansion budget is 1,152,000 notes per lane.

A lane holds `bars`, `loop`, `enabled` and sorted, non-overlapping `placements`. Each placement has a unique string ID, name, absolute startTick (960 ticks per beat), 1–16 bars, enabled flag and up to 256 notes with local ticks. New clips default to one enabled, empty bar named after the track. A populated single pattern acts as placement `original` at tick zero. You can edit that ID directly or duplicate its full time range without an explicit `arrange` step. Readback keeps the single pattern shape until an arrangement edit commits. Undo restores that exact shape. Empty drafts reserve no time. Explicit empty placements reserve their duration. The lane grows to fit edits. Use `lane` to shorten it without cutting off clips. Deleting the final placement clears the lane. Use duplicate in place of legacy `clip-double`. MIDI and region edits share the arrangement undo stack.

## Arrangement automation

Use `./relay automation-targets TRACK` to discover addresses, names, ranges, current values and stepped controls. Append a JSON object with a single `target` to query one address. Copy that target exactly. Track gain and sends use 0–1 amplitude, pan uses −1 to 1 and mute uses 0 or 1. A send includes a stable return track ID. Instrument and insert parameters use native units and numeric parameter IDs. Insert addresses also require the device instance UUID.

```sh
./relay automation-edit "$track" "$revision" '{"action":"replace","target":{"kind":"gain"},"points":[{"tick":0,"value":0.2,"shape":"linear"},{"tick":3840,"value":0.6,"shape":"hold"}]}'
```

Read the new revision after every change. Each track's `automation` array contains targets, points and enabled flags. To change one point, replace the lane using its current revision. Each point controls the segment to its right. Use increasing integer ticks at 960 PPQ and either linear or hold. Stepped targets require integral values and hold. The first and last values extend to the arrangement boundaries.

- `automation-edit TRACK REV JSON` accepts replace (points and optional enabled), enable (enabled boolean), or delete. Each action requires target. A replace retains the existing enabled state by default.
- Pass an object containing an `edits` array instead for an atomic group on that track. One revision and one undo step cover the batch.
- `automation-reset TRACK REV` re-enables all lanes on that track.
- Queries and edits use the same operations on the JSON channel. Target examples include `{"kind":"send","return":"t4"}`, `{"kind":"instrument","parameter":7}` and `{"kind":"insert","device":"UUID","parameter":0}`.
- Version 6 stores up to 128 lanes and 131072 points total per track. Delete lanes before removing their destination return or effect. Disabled send lanes reserve their routing dependencies. Projects without automation keep their previous minimum format.

Playback reports one entry per lane in each track’s `automationStatus`. Match by `target`. Mixer lanes use `mode: sample` and expose the last evaluated `value` after rendering. Inactive lanes report `disabled`. AU entries report `scheduled` or `block`, the manual `base`, requested `value`, `failures` and `lastError`. A requested value alone cannot confirm audible output.

Manual gain, pan, mute and send edits disable the matching lane in the same undo step. Use an enable action or `automation-reset` to resume. Disable an active AU lane before writing that parameter directly, and disable instrument lanes before using instrument snapshots. Full project save and recall preserve manual bases independently.

Use `./relay ui automation on` or `off` to change the arrangement view. To choose a lane use `./relay ui automation on --track "$track" --parameter '{"kind":"pan"}'`. The JSON equivalent is `{"op":"ui","action":"automation","mode":"on","track":"t0","target":{"kind":"pan"}}`. UI state includes `automationMode` and each strip’s `automationTarget` (null if hidden). Use `ui reveal` separately to scroll. These commands leave the selection, project revision and audio unchanged.

## MIDI recording

All connected MIDI inputs feed the explicitly armed instruments and samplers. Every physical event enters one shared take before fan-out. Arm state is temporary and survives selection and reordering. Opening a project clears it. With no arms, keyboard audition follows selection and recording requires an arm.

| CLI | Behavior |
| --- | --- |
| `track-arm TRACK REV '{"armed":true}'` | Select and exclusively arm. Add `"additive":true` to preserve other arms. Set armed to false to release one destination. |
| `record-mode REV replace\|overdub\|protect` | Set the session preference while idle. The JSON field is mode. |
| `record-start REV [JSON]` | Freeze arms, tempo, mode and loop. Optional `{"mode":"overdub","loopId":"…"}` overrides mode for one take and checks the active `loopBrace.id` (legacy `auditionLoop.selectionId` also accepted). |
| `record-take` | Read the last committed performance in chronological order, before loop folding. Returns not_found until one exists. |
| `record-state` | Read revision and recording state. A valid pending take includes notes with local ticks. |
| `record-stop REV` | End the take and attempt one atomic commit. Playback continues. Pause or Stop also ends recording. |
| `record-commit REV [JSON]` | Retry a pending take. Supply `{"startTick":7680}` or `{"atCursor":true}` to relocate. |
| `record-cancel REV` | Discard the active or pending take and leave the existing arrangement intact. |

Use the CLI verb as the JSON op, with `track`, `revision` and any JSON fields at the top level. Read the new revision after every command. Project and status include a recording summary. Inspect `recording.state` (idle, recording, pending), destination IDs in `tracks`, client attribution, noteCount and failed. A placement conflict returns an error with the new revision and pending state. Read record-state before retrying. A completely empty performance creates no history. A successful multitrack take is one project undo.

Timing uses 960 ticks per beat without grid quantization. CC64 extends note lengths. Other controller gestures, channel information and pitch bends are not stored. Same-pitch retriggers shorten the preceding note and simultaneous strikes merge at the strongest velocity. Held notes end at stop. The take holds up to 65,536 attacks and 262,144 supported events. Overflow or input drops invalidate the take.

Recording starts at the cursor or joins playback. Set `loop-set` before starting to enable loop recording without starting playback. A cursor outside the loop starts at its left edge. All armed tracks use the same time range, regardless of the tracks used for range-select. While active, record-state includes a one-based pass counter. Changing the loop or mode requires finishing the take first.

- **Replace** (initial mode) writes only the traversed interval, including rests. The last visit wins at each position. An entirely silent take is ignored.
- **Overdub** layers all passes with existing MIDI. Coincident same-key attacks in the arrangement use the latest take velocity. Gates crossing the wrap split and retrigger.
- In loop overdub, earlier passes play alongside the existing sequence without feeding the recorder. Replace silences armed MIDI sequences during the take. If preview exceeds its budget, `monitorOverload` is true and preview stops. Inspect `failed` separately for capture errors.
- **Protect** keeps the earlier linear, empty-space-only workflow. It rejects active loops.

Record-take and valid pending takes include startTick, lengthTicks, passes and notes with tick relative to the start of the continuous performance. Add startTick before wrapping into the reported loop. Only the most recent committed performance is retained in memory until project replacement or quit. Save persists the resulting clips. Relocating a pending take places every pass sequentially into empty space.

Editing source notes affects every repetition in the same placement. Recording into a repeated placement separates its passes to keep the punch local. Disabled clips, concurrent MIDI edits or capacity conflicts can leave a take pending. Resolve before retrying. The editor requires whole-bar placements up to 16 bars and 256 notes each. A sustained note across a required split retriggers. Recover oversized takes through record-state. Pending takes live in memory only. Commit or cancel before saving, replacing the project or quitting.

## Audio recording

Audio uses the same revision checks, track arms, transport, audition loop and take commands as MIDI. Discover the current input via `project.audioInput` or `status.audioInput`. Opening a project turns off the device and clears temporary routes and arms. Recording does not ask for microphone permission automatically.

| CLI | Behavior |
| --- | --- |
| `midi-add REV` | Insert and select a silent MIDI track with no plug-in. Arm, record, edit or remove it like an instrument track. The project uses version 10 while these tracks exist. |
| `audio-add REV` | Insert a region-only audio lane, initially External with Auto monitoring. Read the new selected ID. The document uses kind `sample`, source `relay:audio` and explicit region sources. |
| `audio-input REV '{"enabled":true}'` | Explicitly enable the default input, requesting macOS permission if needed. Use false to close it. When an operation token is returned, wait for completion. |
| `audio-route TRACK REV '{"source":"external","monitor":"auto"}'` | Route a sampler or audio lane. Sources are `external` (first pair), `left`, `right`, `resample` (master) or `midi` (sampler only). Monitor is `in`, `auto` or `off`. Resample requires Off. MIDI requires Auto. Read back `input`, `monitor` and `audioLane` on the track. |
| `track-arm TRACK REV '{"armed":true}'` | Arm the destination. Use additive for multiple audio lanes. Record audio and MIDI in separate takes. Disable full-source playback on the destination. |
| `record-start REV [JSON]` | Start or join transport after writer preparation. Optional loopId checks the active audition loop. Omit MIDI mode. Wait for the operation. |
| `record-state` | Read recording state, frames, sampleRate, destination files and failure status. Audio adds preparing and finalizing to the MIDI states. |
| `record-stop REV` | Stop capture and keep transport running. Wait for the operation before using the recorded regions. Pause and Stop finalize automatically. |
| `record-take` | Read the last committed take. Audio includes files by track, startFrame, frames, lagFrames and loop bounds in device frames. |
| `record-commit REV [JSON]` | Retry a pending placement after reviewing conflicts. Set atCursor or startTick to place the complete performance linearly in free space. |
| `record-cancel REV` | Cancel an active or pending take. Unfinished files are cleaned up asynchronously. Already finalized WAVs remain on disk. |

Use the CLI verb as the JSON op. Pass fields at the top level and wait with `./relay wait OPERATION` whenever a command returns an operation token. Re-read revision after every completion. In particular, a failed placement may have a pending take with a new revision. A failed capture cannot be committed. Inspect its files and cancel before continuing.

External recording uses dry mono (duplicated) or stereo input at the output rate. Auto monitors while armed, In always monitors, Off leaves monitoring to your interface. Use headphones to avoid feedback. The first timestamped input/output lag determines the leading frames to skip and the corresponding tail to drain. Independent device clocks can drift. A detected discontinuity, overrun or missing tail fails the take. Resampling excludes the recording destinations and taps the final stereo output.

Relay writes unique stereo float WAVs in `<project stem> Media/Recorded` beside a saved project or `~/Music/Relay/Recorded` for an unsaved project. A feed shared by several tracks is written once. Keep these files with the project. Save As retains absolute references. Publication requires a local filesystem with hard links. Failed writes may leave a recoverable .partial file. Linear recording ends at the one-hour timeline boundary. Looped takes can write one hour total. The writer switches to RF64 for large files. Allow about 1.38 GB per hour per distinct feed at 48 kHz. Loop recording retains the complete WAV and places the last visit to each position. One undo restores all destination regions.

## Named sessions

Run `make instances` once to build the worker and signed secondary desktop without replacing the primary app. Close secondary desktops before rebuilding their bundle. For worker-only use, `make desktop` builds the binary.

```sh
./relay sessions
./relay session-create drums
./relay session-create mix --desktop
./relay --session drums commands
./relay --session drums project
./relay --session mix status
./relay --session drums session-close
```

Give each agent a distinct `RELAY_SESSION` environment variable or use the explicit flag on **every** call including waits. The flag wins. Names start with a lowercase ASCII letter and contain up to 48 lowercase letters, digits or hyphens. Omission or `default` targets the original desktop. Named sessions reject `RELAY_HOME`. A missing worker never falls back to the default. A name addresses a running process, with independent history, revisions and IPC in `.local/sessions/NAME`. A new process starts with an empty project. Save before closing. Close requests are asynchronous, so check `sessions` for exit. Desktop plug-ins may prompt for confirmation. Session names isolate routing, not access permissions.

Workers have no window, hardware audio, playback clock or MIDI input. Use `commands` for available operations. Named desktops have live audio and can share the speakers, so avoid simultaneous playback unless intentional. Only the default desktop subscribes to physical MIDI. Keep each project in one session and use independent copies for variations. Pre-upgrade applications cannot enforce ownership. Run `make test-instances` for disposable worker integration tests.

### Song boundary

`./relay project` returns `songEnd` with the exclusive `frame` at the session sample rate, the first `tick` landing on or after that frame and the elapsed `seconds`. The latest audio edge, enabled sampler pass, enabled MIDI placement (including rests), or enabled automation endpoint determines the boundary. Unused lane capacity, mute, solo, the loop brace and the playhead have no effect. An empty arrangement reports zero. Fit uses that boundary with a minimum span of one beat and an eight-bar view when empty. A small cap at the bottom of the ruler marks the end. Playback and recording may continue past the marker.

### Headless mix render

Use `./relay render-check` for the whole song or `./relay render-check START_TICK END_TICK` for a range. The JSON op is `render-check` with optional paired `startTick` and `endTick`. This is a read-only calculation. It creates no files and starts no operation. `project.renderCheck` returns the same whole-song check. `commands.renderLimits` describes the maximum timeline end in seconds, maximum WAV frame count, bytes per frame and headless requirement.

The result includes `revision`, `sampleRate`, `bpm`, the requested start and exclusive end in ticks and frames, and `fits`. The maximum exclusive end for this start is `maxEndFrame`, or `maxEndTick` for explicit tick ranges. The tighter `limit` is `render_horizon` (the first hour from timeline zero) or `wav_capacity` (stereo float WAV payload from the selected start). A false result reports the limiting code, `empty_song` or `invalid_range` in `reason`. Render rejects these ranges synchronously with that code. A song beyond the limit remains editable and its reported length stays intact.

Preflight uses the current session rate. Run it in the target headless worker and use its revision for the export. A positive check covers range and format size only. It cannot predict file permissions, free disk space, media reads or plug-in behavior.

Use `./relay render mix.wav REV` to render the whole song. Omit both ticks on the wire, as in `{"op":"render","path":"/absolute/mix.wav","revision":"REV"}`. The export starts at frame zero and preserves the exact final frame boundary even between ticks. An empty arrangement returns `empty_song`. Use an explicit range to include a longer effect tail.

Use a named worker with a project file independent of any desktop session. For example, with an existing copy at `/path/to/copy.relayproject`, the following renders the first four bars. Substitute the revisions and operation IDs returned by the preceding commands.

```sh
./relay session-create bounce
export RELAY_SESSION=bounce
./relay project
./relay project-open REV /path/to/copy.relayproject
./relay wait OPEN_ID
./relay render-check 0 15360
./relay render mix.wav 0 15360 OPEN_REV
./relay wait RENDER_ID
./relay session-close
unset RELAY_SESSION
```

Wire request for the same export is `{"op":"render","path":"/absolute/mix.wav","startTick":0,"endTick":15360,"revision":"OPEN_REV"}`. The half-open range uses integer ticks, 960 per quarter, within the first hour. The worker processes from zero to reconstruct notes, automation and effect tails, then trims graph latency. To include a trailing decay, extend the end. Timeline placement and clip loops follow playback. The audition loop is ignored.

On success the receipt’s `result` contains `path`, `sampleRate` (48000), `channels` (2), `frames`, `peak` (linear), `startTick` and `endTick`. The top-level path still identifies the project. The master mix is a stereo 32-bit float WAV with no normalization. Existing files are never replaced. The operation leaves the revision unchanged. While rendering, only `commands`, `operation` (including `wait`) and `control-state` are available in that worker. Use a separate session for concurrent editing. A worker needs access to all referenced media and plug-ins. Dynamic latency, unsupported offline plug-ins, stream errors and invalid samples can fail a render. Check the final receipt before consuming a file. No cancellation, stem splitting, hardware inserts or distributed scheduling yet.


### Finite clip repetition

On an audio region, right-click **Loop Clip** then drag its right edge. The source window repeats only inside the placement. The `repeat` action of `regions-edit` uses the same rule. Readback reports the window length (`repeatFrames`), optional phase within it (`phaseFrames`, default zero) and placement length (`lengthFrames`). Splitting, trimming and copying part of a region preserve phase. Set warp markers before enabling repetition. Tempo follow scales a warped repeat.

Project version 9 stores bounded audio and MIDI repetitions. Opening older projects retains one authored pass of each previously repeating lane. The legacy sampler `loop` flag now enables a single full-source pass from zero. Explicitly extend clips to recreate any additional cycles you intended. Use Save As to retain the previous file.
