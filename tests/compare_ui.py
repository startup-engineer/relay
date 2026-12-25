"""Compare offline AppKit and waveform timings, alternating build order."""
import argparse
from pathlib import Path
import re
from statistics import median
import subprocess


def measure(directory, project):
    def run(target, *args):
        return subprocess.run([directory / target, *args], check=True,
                              capture_output=True, text=True).stdout

    def number(pattern, output):
        match = re.search(pattern, output)
        if not match:
            raise ValueError(output)
        return float(match[1])

    clicks = run("desktop-clicks")
    paint = run("paint-test")
    data = {
        "handler pair p95 us": number(r"pair p95 ([\d.]+)", clicks),
        "worst scroll step ms": number(r"Worst step ([\d.]+)", clicks),
        "dense lane ms": number(r"676pt.*: ([\d.]+)", paint),
        "dense sampler ms": number(r"1028pt.*: ([\d.]+)", paint),
    }
    if "Cold window" in clicks:
        data["cold window ms"] = number(r"Cold window ([\d.]+)", clicks)
    if project:
        lanes = run("lane-redraw", project)
        for stage in ("read", "decode", "stage", "cold pages", "pages @2x", "install", "Uncached raster median"):
            data[f"{stage} ms"] = number(rf"{stage} ([\d.]+)", lanes)
        data["first draw ms"] = number(r"first draw ([\d.]+)", lanes)
        data["cached p95 ms"] = number(r"p95 ([\d.]+)", lanes)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("--project", type=Path)
    parser.add_argument("--runs", type=int, default=5)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("Provide at least one trial")
    results = [[], []]
    builds = [args.baseline, Path("build")]
    for trial in range(args.runs):
        for index in (trial % 2, 1 - trial % 2):
            results[index].append(measure(builds[index], args.project))
    print(f"Median of {args.runs} trials       before    after")
    for key in results[0][0]:
        if not all(key in row for side in results for row in side):
            continue  # Older desktop-clicks builds omit the cold-window timing.
        values = [median(row[key] for row in side) for side in results]
        print(f"{key:24} {values[0]:8.3f} {values[1]:8.3f}")


if __name__ == "__main__":
    main()
