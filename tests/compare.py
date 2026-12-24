"""Alternate offline builds, retain raw timings and summarize matched workloads."""
import argparse
import csv
from datetime import datetime, timezone
import io
from pathlib import Path
from statistics import median
import subprocess


def run(binary, plugins):
    result = subprocess.run([str(binary.resolve()), *plugins], text=True,
                            capture_output=True, check=True)
    rows = list(csv.DictReader(io.StringIO(result.stdout)))
    if not rows:
        raise ValueError(f"No measurements from {binary}")
    return {(r["workload"], int(r["frames"])): r for r in rows}


def summarize(results):
    first = results["before"][0]
    if any(batch.keys() != first.keys() for runs in results.values() for batch in runs):
        raise ValueError("Workload mismatch. Rebuild both with the same benchmark.")
    print("workload   frames     median us (before / after)    p99 us (before / after)    misses")
    for key in first:
        def pair(metric):
            values = [median(float(batch[key][metric]) for batch in results[side])
                      for side in ("before", "after")]
            return f"{values[0]:8.2f} / {values[1]:8.2f}"
        misses = [sum(int(batch[key]["misses"]) for batch in results[side])
                  for side in ("before", "after")]
        print(f"{key[0]:10} {key[1]:6}   {pair('median_us')}           "
              f"{pair('p99_us')}      {misses[0]} / {misses[1]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("--candidate", type=Path, default=Path("build/benchmark"))
    parser.add_argument("plugins", nargs="*")
    parser.add_argument("--runs", type=int, default=4)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("Use at least one trial")
    builds = {"before": args.baseline, "after": args.candidate}
    results = {side: [] for side in builds}
    for trial in range(args.runs):
        order = list(builds)
        if trial % 2:
            order.reverse()
        for side in order:
            results[side].append(run(builds[side], args.plugins))
    summarize(results)
    folder = Path(".local/benchmarks")
    folder.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    path = folder / f"{stamp}.csv"
    with path.open("x", newline="") as file:
        writer = csv.writer(file)
        example = next(iter(results["before"][0].values()))
        writer.writerow(["build", "trial", "plugins", *example.keys()])
        for side, runs in results.items():
            for trial, batch in enumerate(runs, 1):
                for row in batch.values():
                    writer.writerow([side, trial, " ".join(args.plugins), *row.values()])
    print(path)


if __name__ == "__main__":
    main()
