# Relay

Local macOS audio host for a producer and a programmatic collaborator. Phase 1 uses Objective-C++, Audio Units v2, Core Audio, Core MIDI and a local JSON control client. Requires Xcode command-line tools, Python 3 and installed licensed plug-ins. No hosted service, bundled plug-ins, microphone recording or network listener.

## Relay desktop

Double-click Relay.app in the checkout. Keep the bundle here so the local control client and app share .local/session. Pin the app to the Dock for quick access. Developers can build it with `make app` after closing Relay. The app and CLI share one host lock.

- Choose an installed AUv2 instrument and click **+ Instrument**. Open its editor from the track. Select routes all startup MIDI sources to one instrument. Selecting a sample disconnects keyboard input. Panic releases notes and resets sustain. The counters show received note-on and note-off totals, including velocity-zero releases. Panic does not reset totals.
- **+ Sample** loads up to two minutes of WAV, AIFF or CAF audio per track into memory. Play and pause individual loops or all loops. The waveform shows sample position. There is no tempo sync, chopping, warping, sequencing or effects chain yet.
- Up to 32 tracks share a stereo output. Each has level, pan, mute and solo. The master peak meter is pre-clamp. Keep levels low. Desktop capture writes the mixed output.
- **Save** writes a local .relayproject with track identities, selected track, mixer settings, AU state and sample paths. Use **Save As** for versions. Reopen from **Open**. Keep the original samples in place. Playback resumes paused. Only open trusted projects and plug-ins. Save often, especially after manual editor changes, which may not update the dirty flag. The app prompts on exit and does not autosave.
- Agent commands include `./relay tracks`, `./relay select TRACK_ID` and `./relay panic`. Parameter commands act on the selected instrument. Check selection before edits and save a named snapshot first. Desktop snapshot names are scoped to track IDs and accept up to 14 alphanumeric characters. Playback and project controls are currently in the UI.

Desktop validation included launch at 44.1 kHz with three MIDI sources, saving and reopening a Serum2 and XO project, and reading Serum parameters. The test suite checks mixer arithmetic, synthetic MIDI event handling, decoding a silent test fixture and saving and reopening sample references. Audible output, sustain behavior across controllers, and full state restoration for other plug-ins require hardware testing. The legacy CLI notes below apply to single-instrument sessions.

## Single-instrument CLI

Connect a keyboard before starting. Use a normal macOS Terminal with access to audio services. Start with your monitoring level low.

```sh
cd ~/Source/relay
make test
./relay open Serum2
```

This first live path targets one stereo instrument, the default output and all MIDI sources present at launch. Close the editor or run ./relay quit for a clean shutdown. If macOS audio services are unavailable use ./relay offline Serum2 for control work without playback. Leave that terminal open. In a second terminal or a Codex session opened in the same directory:

```sh
cd ~/Source/relay
./relay status
./relay list 'Main Vol'
./relay get 0
./relay save A
./relay set 0 0.24
./relay get 0
./relay restore A
./relay capture 5
./relay quit
```

Check the ID and range first. ID 0 is Main Vol on the tested Serum 2 build. The capture command requires live output. It overwrites .local/session/recent.wav with up to 28 seconds from a 30-second stereo buffer. Only the instrument output is captured.

## Compatibility

./relay plugins lists installed system AU bundles without opening them. ./relay probe 'BA-1' starts an isolated process to inspect the first component in that bundle and check one parameter against the plug-in's saved state. Only probe trusted plug-ins. A successful probe does not validate playback, the entire patch or the editor.

| Bundle | Parameters | Offline single-control snapshot test |
| --- | ---: | --- |
| Serum2 | 2622 | Passed |
| BA-1 | 45 | Passed |
| ValhallaRoomAU64 | 22 | Passed |
| ValhallaSupermassive | 18 | Passed |
| FabFilter Pro-Q 4 | 600 | State read returned -1 |

On the development machine, the restricted process could not reach the audio device or system registry. The offline fallback uses the installed AUv2 factory directly, with no host instance. Some plugins require a valid host and can reject calls or crash. Use the regular system host for final validation. Effects are probe-only. VST3, chains, transport and a timeline are future work.

## State and tests

The local client atomically exchanges JSON files, with one outstanding request and a single host lock per session. Reads query the current AU value on demand. No push events yet. Plug-in state and values edited through Relay are stored in private local property lists. Live and offline sessions have separate slots. Clean shutdown saves last and startup recalls it. Force quits may lose changes.

make test uses a temporary session and exercises Serum discovery, set/get, restore and a fresh process restart. Hardware acceptance is still pending. Check editor opening, moving a knob in both directions, physical MIDI input, increasing frame count, audible stereo output, playback of recent.wav and reopening after a clean quit. Pro-Q needs a second test with the system host.
