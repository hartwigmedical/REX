#!/usr/bin/env python3
"""Run the local full-depth drawing checks and compare release builds."""
import argparse
import pathlib
import re
import statistics
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
TOUR = ROOT / "tools/check-rendering.tour"


def measurements(executable):
    with tempfile.TemporaryDirectory(prefix="rex-render-") as folder:
        subprocess.run([str(executable.resolve()), "--tour", str(TOUR), "--tour-root", str(ROOT),
                        "--tour-out", folder], check=True, timeout=240, cwd=ROOT)
        problems = pathlib.Path(folder, "problems.txt")
        if problems.exists():
            raise RuntimeError(problems.read_text())
        lines = pathlib.Path(folder, "measurements.txt").read_text().splitlines()
    timings = {}
    checked = {"drawcheck": set(), "rendercheck": set()}
    for line in lines:
        if line.startswith(("drawcheck", "rendercheck")):
            match = re.fullmatch(r"(drawcheck|rendercheck) ([1-9]\d* reads of .+): (identical|within one shade), .+", line)
            if not match:
                raise RuntimeError(line)
            check, view, result = match.groups()
            if (check == "drawcheck") != (result == "identical") or view in checked[check]:
                raise RuntimeError(line)
            checked[check].add(view)
        elif line.startswith("render "):
            match = re.fullmatch(r"render (.+) in the background: median ([0-9.]+) ms, best .+", line)
            if not match or match[1] in timings:
                raise RuntimeError(line)
            timings[match[1]] = float(match[2])
    # One GIAB track twice, then two tracks and finally three.
    if len(timings) != 7 or any(views != timings.keys() for views in checked.values()):
        raise RuntimeError("Missing drawing check or timing. Verify the GIAB and synthetic fixtures.")
    return timings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=pathlib.Path, help="REX executable in a release build")
    parser.add_argument("--before", type=pathlib.Path)
    parser.add_argument("--runs", type=int, default=1)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    builds = [args.before, args.app] if args.before else [args.app]
    runs = [[] for _ in builds]
    for run in range(args.runs):
        order = list(enumerate(builds))
        for index, executable in (reversed(order) if run % 2 else order):
            sample = measurements(executable)
            if runs[0] and sample.keys() != runs[0][0].keys():
                raise RuntimeError("Workloads differ between runs")
            runs[index].append(sample)
    print("PASS drawing and rendering checks. Median background render times in ms")
    for view in runs[0][0]:
        medians = [statistics.median(result[view] for result in group) for group in runs]
        print(view, " -> ".join(f"{value:.2f}" for value in medians))


if __name__ == "__main__":
    main()
