# Blind listening bench

After running the optional stretch comparison, use Python 3 and FFmpeg to make a local player from its WAVs.

```sh
python3 tests/listen/build.py .local/stretch-comparison
open .local/stretch-comparison/listen.html
```

Use the same output directory you supplied to the benchmark. The builder replaces its own `listen.html` and `comparison-{120,145}.wav` files. Keep the directory private. The page embeds all 21 uncompressed stereo recordings. It works offline without a server.

The player measures integrated loudness and true peak with FFmpeg loudnorm, then applies one fixed gain per file. The common target is −18 LUFS or lower to keep all measured true peaks at or below −1.5 dBTP. No limiter, dynamic adjustment or lossy encoding is applied. The browser may resample at the device boundary.

Use Space for playback and 1/2/3 to switch synchronized streams with a short gain ramp. Drag over the source waveform to repeat a passage. Switching to Original keeps the fractional position and changes playback duration to native tempo. Blind test randomizes the engine order per source and tempo. Reveal keeps the same order. This is a preference check, not a statistically controlled ABX test.

Each stereo reel plays the first three seconds of drums, chords and vocal in turn. Each group contains Relay, Rubber Band R3, then Signalsmith. There are short boundary fades and a quarter-second silence between clips. The untouched floating-point renders may exceed 0 dBFS, so prefer the matched player or reels for auditioning.

## Verification

Check both tempos and all three fixtures. Each group must have equal output frame counts. Check blind mode and reveal while playing, keyboard switching, loop drag, clear loop and original tempo. Test a missing input and a length mismatch before comparing new engine versions. The builder should reject both.

## Extreme duration test

Use eight beats at 134 BPM for the vocal, 130 BPM for chords and 120 BPM for
bowed strings. Trim at a downbeat to within two frames at 48 kHz. The input
order differs from the standard drum comparison. With the same dependencies
as the [stretch bench](../README.md), use a new output directory.

```sh
tests/stretch-compare.sh .local/extreme vocal.wav chords.wav strings.wav --extreme
python3 tests/listen/build.py .local/extreme
open .local/extreme/listen.html
```

The offline test changes the endpoint tick while keeping the original BPM
to represent 0.5×, 2× and 4× duration exactly. Relay uses Stretch on all
three loops. Each engine gets the same original audio and target frame count.
The CSV and file suffixes use 50, 200 and 400 percent of source duration.
The player displays equivalent BPM. The synthetic tone and impulse probes
use the same duration multiples, keeping Beats for the impulse probe.

Reels play vocal, chords, then strings. Each engine gets 1.75 seconds at
half length and five seconds at double or quadruple length. Audition
sustained notes and the silence before attacks in addition to checking
pitch and isolated impulse timing. These ratios are stress tests and
may produce artifacts that do not occur at moderate tempo changes.
