"""Build a private, self-contained listening test from the comparison WAVs."""
import argparse
import base64
import json
import math
from pathlib import Path
import subprocess
import wave

ENGINES = ('relay', 'rubberband', 'signalsmith')
STANDARD = (('drums', 'chords', 'vocal'), (120, 145))
EXTREME = (('vocal', 'chords', 'strings'), (50, 200, 400))


def measure(path):
    # First pass only. Apply one constant gain per clip, never a limiter.
    result = subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-i', str(path),
                             '-af', 'loudnorm=print_format=json', '-f', 'null', '-'],
                            capture_output=True, text=True, check=True)
    stats, _ = json.JSONDecoder().raw_decode(result.stderr[result.stderr.rindex('{'):])
    loudness, peak = float(stats['input_i']), float(stats['input_tp'])
    if not math.isfinite(loudness + peak):
        raise ValueError(f'No measurable signal in {path}')
    return loudness, peak


def encode(path):
    args = ['ffmpeg', '-v', 'error', '-nostdin', '-i', str(path), '-ac', '2',
            '-ar', '48000', '-f', 'f32le', '-']
    return base64.b64encode(subprocess.check_output(args)).decode('ascii')


def reel(folder, paths, levels, target, tempo, sources, seconds):
    # Leave 250 ms between cuts. Attenuate in
    # floating point before conversion. Do not clip inter-sample peaks.
    with wave.open(str(folder / f'comparison-{tempo}.wav'), 'wb') as output:
        output.setparams((2, 2, 48000, 0, 'NONE', 'none'))
        for source in sources:
            for engine in ENGINES:
                key = f'{source}-{tempo}-{engine}'
                gain = target - levels[key][0]
                filters = f'volume={gain}dB,afade=t=in:d=0.003,afade=t=out:st={seconds-.04}:d=0.04'
                args = ['ffmpeg', '-v', 'error', '-nostdin', '-i', str(paths[key]),
                        '-af', filters, '-t', str(seconds), '-ar', '48000', '-ac', '2', '-f', 's16le', '-']
                output.writeframes(subprocess.check_output(args))
                output.writeframes(bytes(48000))


def create(folder):
    extreme = (folder / 'strings-original.wav').exists()
    sources, targets = EXTREME if extreme else STANDARD
    keys = [f'{s}-original' for s in sources]
    keys.extend(f'{s}-{t}-{e}' for s in sources for t in targets for e in ENGINES)
    paths = {key: folder / f'{key}.wav' for key in keys}
    levels = {key: measure(path) for key, path in paths.items()}
    target = min(-18, *(loudness - peak - 1.5 for loudness, peak in levels.values()))
    data = {key: dict(db=target-levels[key][0], pcm=encode(path)) for key, path in paths.items()}
    for source in sources:
        for tempo in targets:
            if len({len(data[f'{source}-{tempo}-{e}']['pcm']) for e in ENGINES}) != 1:
                raise ValueError(f'Frame counts differ for {source} at {tempo} BPM')
    for tempo in targets:
        reel(folder, paths, levels, target, tempo, sources, (1.75 if tempo == 50 else 5) if extreme else 3)
    template = Path(__file__).with_name('player.html').read_text()
    page = template.replace('__DATA__', json.dumps(data)).replace('__TARGET__', f'{target:.1f}')
    page = page.replace('__EXTREME__', json.dumps(extreme))
    output = folder / 'listen.html'
    output.write_text(page)
    print(output, f'{target:.2f} LUFS, true peak <= -1.5 dBTP')
    for key, row in data.items():
        print(key, f"{row['db']:+.2f} dB")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    create(parser.parse_args().folder.resolve())
