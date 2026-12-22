#!/usr/bin/env python3
"""The one place to measure a change to REX: its speed and memory, saved, and
compared with the run before.

    python3 tools/perf.py                      build, measure, compare with the last run
    python3 tools/perf.py --baseline <run>     compare with that run instead
    python3 tools/perf.py --compare <old> <new>   only print two runs side by side
    python3 tools/perf.py --record             also write this run's headline into docs/performance.md

Each run is saved in its own folder in the main checkout's scratch/perf/,
named by when and from which commit, +dirty for uncommitted changes:

    perf.json, perf.txt                       rex perf: windows built and cached, a seeded
                                              session, both engines, panning and zooming
    requests.speedscope.json                  a time profile of the windows, stage by stage
    session.tsv, session.tour                 every fetch of the session, and the same session
                                              as a tour for the app
    perf.tour, drawing/, rex-timed.tsv        the app through tools/perf.tour: drawcheck,
                                              rendercheck, end-to-end and render times, memory
    summary.json, summary.txt, headline.md    every number, its change from the baseline, and
                                              the few that say where REX stands

A run fails when a drawing check fails, a read count changes, or a gated
number grows past the tolerance: a faster REX must still show every read.
"""
import argparse
import datetime
import json
import pathlib
import re
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parents[1]
BAM = "test_data/HG002_SV_V38.redux.bam"
# How far a number may grow before it counts: a share of it, plus a floor for
# timings, whose clocks and scheduling jitter by about that much. rex perf
# writes its own floors, and the app's render times take this one.
CLI_FLOOR_MS = 0.2


def git(*arguments):
    return subprocess.run(["git", *arguments], cwd=HERE, check=True, capture_output=True, text=True).stdout.strip()


# The main checkout holds the test data and every run, whichever worktree is measured.
MAIN = pathlib.Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")).parent
RUNS = MAIN / "scratch/perf"


class Failed(Exception):
    pass


def metric(value, gate, floor=0.0):
    """gate: time and bytes fail past the tolerance, exact on any change, info never."""
    return {"value": value, "gate": gate, "floor": floor}


def cli(rex, run, arguments):
    """rex perf, every part: its numbers as it gates them, the machine and the workload."""
    with open(run / "perf.txt", "w") as log:
        subprocess.run([str(rex), "perf", BAM, "--out", str(run), "--iterations", str(arguments.iterations),
                        "--actions", str(arguments.actions)],
                       cwd=MAIN, check=True, stdout=log, stderr=subprocess.STDOUT)
    report = json.loads((run / "perf.json").read_text())
    metrics = {entry["name"]: metric(entry["value"], entry["gate"], entry["floor"]) for entry in report["metrics"]}
    return metrics, report["environment"], report["options"]


def drawing(app, run):
    folder = run / "drawing"
    folder.mkdir()
    tour = shutil.copy(HERE / "tools/perf.tour", run / "perf.tour")
    finished = subprocess.run([str(app), "--tour", str(HERE / "tools/perf.tour"), "--tour-root", str(MAIN),
                               "--tour-out", str(folder)],
                              cwd=MAIN, timeout=900, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    metrics, failures, checks = {}, [], {"drawcheck": 0, "rendercheck": 0}
    # Kept with the run rather than thrown, so what was measured before it is saved too.
    if finished.returncode != 0:
        failures.append(f"the app exited with status {finished.returncode}")
    problems = folder / "problems.txt"
    if problems.exists():
        failures.append("the tour: " + problems.read_text().strip())
    measured = folder / "measurements.txt"
    view, track = None, 0
    for line in measured.read_text().splitlines() if measured.exists() else []:
        if found := re.fullmatch(r"(drawcheck|rendercheck) \d+ reads of .+?: (.+)", line):
            check, result = found.groups()
            checks[check] += 1
            # A picture drawn in bands may come out one shade from the view's own, no further.
            if not (result.startswith("identical")
                    or (check == "rendercheck" and result.startswith("within one shade"))):
                failures.append(line)
        elif found := re.fullmatch(r"render (\d+) reads of (.+) in the background: median ([0-9.]+) ms, best .+", line):
            reads, locus, ms = found.groups()
            # Each open BAM's track is timed at the same view, in the order shown.
            track = track + 1 if locus == view else 1
            view = locus
            metrics[f"render {locus} track {track} ms"] = metric(float(ms), "time", CLI_FLOOR_MS)
            metrics[f"render {locus} track {track} reads"] = metric(int(reads), "exact")
        elif found := re.fullmatch(r"timed (\S+) ([0-9.]+) ms, held ([0-9.]+) ms, landed ([0-9.]+) ms", line):
            label, shown, held, _landed = found.groups()
            # Shown, never held to: one launch's view times move with the Mac's other work
            # and the app's cold start, as four launches of one build took 38 to 72 ms
            # for the first view.
            metrics[f"app {label} shown ms"] = metric(float(shown), "info")
            metrics[f"app {label} main thread held ms"] = metric(float(held), "info")
        elif found := re.fullmatch(r"memory (\S+): footprint (\d+) bytes, peak (\d+) bytes", line):
            label, now, peak = found.groups()
            metrics[f"app memory {label} bytes"] = metric(int(now), "info")
            metrics[f"app memory peak {label} bytes"] = metric(int(peak), "info")
    timed(pathlib.Path(tour), measured, run / "rex-timed.tsv")
    renders = sum(1 for name in metrics if name.startswith("render ") and name.endswith(" ms"))
    if renders == 0 or set(checks.values()) != {renders}:
        failures.append(f"{renders} views timed, {checks['drawcheck']} drawchecks, {checks['rendercheck']} renderchecks")
    return metrics, failures


def timed(tour, measured, table):
    """Each view the app timed: where, how wide, and how long until whole."""
    loci = dict(re.findall(r"^timed (\S+) goto (\S+)$", tour.read_text(), re.MULTILINE))
    rows = ["label\tlocus\tview_bp\tshown_ms\theld_ms\tlanded_ms"]
    for line in measured.read_text().splitlines() if measured.exists() else []:
        if found := re.fullmatch(r"timed (\S+) ([0-9.]+) ms, held ([0-9.]+) ms, landed ([0-9.]+) ms", line):
            label = found[1]
            first, last = loci[label].split(":")[1].replace(",", "").split("-")
            rows.append("\t".join([label, loci[label], str(int(last) - int(first) + 1), *found.groups()[1:]]))
    table.write_text("\n".join(rows) + "\n")


def headline(run, metrics, options):
    """The few numbers that say where REX stands, as docs/performance.md shows them."""
    def value(name):
        return shown(name, metrics[name]["value"]) if name in metrics else "-"
    labels = [name.split()[1] for name in metrics if name.startswith("app ") and name.endswith(" shown ms")]
    lines = [f"Run `{run.name}`.", "",
             "| View | Shown in the app | Main thread held | App memory, peak |", "|---|---:|---:|---:|"]
    def peak(label):
        return next((name for name in metrics if name.startswith(f"app memory peak {label}")), "")
    lines += [f"| {label} | {value(f'app {label} shown ms')} | {value(f'app {label} main thread held ms')} "
              f"| {value(peak(label))} |" for label in labels]
    lines += ["", "| Request | Built | Cached | Window |", "|---|---:|---:|---:|"]
    for locus in options["loci"]:
        cached = next((name for name in metrics if name.startswith(f"request {locus} ") and "cached" in name
                       and name.endswith(" median ms")), None)
        lines.append(f"| {locus} | {value(f'request {locus} rebuild median ms')} | {value(cached) if cached else '-'} "
                     f"| {value(f'request {locus} rebuild window bytes')} |")
    lines += ["", f"Seeded session, seed {options['seed']}: {value('session fetch median ms')} a fetch at the median, "
                  f"{value('session time fetching ms')} fetching in all."]
    return lines


def record(lines):
    """Put the headline between docs/performance.md's markers, in place of the last one."""
    doc = HERE / "docs/performance.md"
    text = doc.read_text()
    start, end = "<!-- perf.py --record writes from here -->", "<!-- to here -->"
    if text.count(start) != 1 or text.count(end) != 1:
        raise Failed(f"docs/performance.md needs one {start} and one {end}")
    before, rest = text.split(start)
    doc.write_text(before + start + "\n" + "\n".join(lines) + "\n" + end + rest.split(end)[1])


def shown(name, value):
    if name.endswith(" ms"):
        return f"{value:,.2f} ms"
    if name.endswith(" bytes"):
        return f"{value / 1048576:,.1f} MB"
    return f"{value:,}"


def compare(now, before, tolerance):
    """Rows of the table, and what failed: lower is better for every number."""
    rows, failures = [], []
    for name, entry in now.items():
        value, gate = entry["value"], entry["gate"]
        old = before.get(name, {}).get("value") if before else None
        if old is None:
            rows.append((name, "", shown(name, value), ""))
            continue
        change = f"{(value - old) / old:+.1%}" if old else ("0.0%" if value == old else "new")
        if gate == "exact" and value != old:
            change += "  CHANGED"
            failures.append(f"{name}: {old} -> {value}")
        elif gate in ("time", "bytes") and value > old * (1 + tolerance) + entry["floor"]:
            change += "  WORSE"
            failures.append(f"{name}: {shown(name, old)} -> {shown(name, value)}")
        elif gate == "info" and value > old * (1 + tolerance):
            change += "  higher"
        elif value < old * (1 - tolerance) - entry["floor"]:
            change += "  better"
        rows.append((name, shown(name, old), shown(name, value), change))
    width = max(len(row[0]) for row in rows)
    lines = [f"{'':<{width}}  {'before':>14}  {'after':>14}  change"]
    lines += [f"{name:<{width}}  {old:>14}  {new:>14}  {change}" for name, old, new, change in rows]
    return lines, failures


def load(name):
    path = pathlib.Path(name)
    path = path if path.is_absolute() or path.exists() else RUNS / name
    summary = path / "summary.json"
    if not summary.exists():
        raise Failed(f"no run at {path}")
    return path, json.loads(summary.read_text())


def last_comparable(run, environment, work):
    """The newest earlier run of the same workload on the same machine and settings."""
    for path in sorted(RUNS.iterdir(), reverse=True):
        if path == run or not (path / "summary.json").exists():
            continue
        summary = json.loads((path / "summary.json").read_text())
        if summary["environment"] == environment and summary["workload"] == work:
            return path, summary
    return None, None


def workload(options):
    """What was measured: rex perf's options, as it reports them, and the app's tour."""
    return {"rex perf": options, "tour": (HERE / "tools/perf.tour").read_text()}


def measure(arguments):
    if not arguments.no_build:
        subprocess.run(["swift", "build", "-c", "release"], cwd=HERE, check=True)
    rex = arguments.rex or HERE / ".build/release/rex"
    app = arguments.app or HERE / ".build/release/REXApp"
    commit = git("rev-parse", "--short", "HEAD")
    dirty = "+dirty" if git("status", "--porcelain", "--untracked-files=no") else ""
    run = RUNS / f"{datetime.datetime.now():%Y-%m-%d-%H%M%S}-{commit}{dirty}"
    run.mkdir(parents=True)
    print(f"measuring {commit}{dirty} into {run}", flush=True)
    metrics, environment, options = cli(rex, run, arguments)
    drawn, failures = drawing(app, run)
    metrics.update(drawn)
    work = workload(options)
    if arguments.baseline:
        baseline, before = load(arguments.baseline)
        if before["environment"] != environment or before["workload"] != work:
            failures.append(f"{baseline.name} measured another workload or machine setting; its numbers are not comparable")
    else:
        baseline, before = last_comparable(run, environment, work)
    table, worse = compare(metrics, before["metrics"] if before else None, arguments.tolerance)
    failures += worse
    heading = [f"run       {run.name}", f"baseline  {baseline.name if baseline else 'none: the first of its kind'}",
               f"tolerance {arguments.tolerance:.0%}, plus {CLI_FLOOR_MS} ms for a timing", ""]
    verdict = ["", "FAIL" if failures else "PASS"] + [f"  {failure}" for failure in failures]
    summary = {"commit": commit, "dirty": bool(dirty), "worktree": str(HERE), "rex": str(rex), "app": str(app),
               "environment": environment,
               "workload": work, "tolerance": arguments.tolerance,
               "baseline": baseline.name if baseline else None, "metrics": metrics, "failures": failures}
    (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (run / "summary.txt").write_text("\n".join(heading + table + verdict) + "\n")
    (run / "headline.md").write_text("\n".join(headline(run, metrics, options)) + "\n")
    if arguments.record:
        record(headline(run, metrics, options))
    print("\n".join(heading + table + verdict))
    return not failures


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--baseline", help="a run to compare with, by folder name or path")
    parser.add_argument("--compare", nargs=2, metavar=("OLD", "NEW"), help="print two saved runs side by side")
    parser.add_argument("--tolerance", type=float, default=0.20)
    parser.add_argument("--iterations", type=int, default=20, help="timed windows per locus and kind")
    parser.add_argument("--actions", type=int, default=200, help="actions in the seeded sessions")
    parser.add_argument("--no-build", action="store_true", help="measure the release build already there")
    parser.add_argument("--record", action="store_true", help="write the headline into docs/performance.md")
    parser.add_argument("--rex", type=pathlib.Path, help="another build's rex")
    parser.add_argument("--app", type=pathlib.Path, help="another build's REXApp, beside its Sparkle")
    arguments = parser.parse_args()
    try:
        if arguments.compare:
            (old, before), (new, after) = load(arguments.compare[0]), load(arguments.compare[1])
            if before["environment"] != after["environment"] or before["workload"] != after["workload"]:
                print("note: the two runs differ in workload or machine settings")
            table, failures = compare(after["metrics"], before["metrics"], arguments.tolerance)
            print("\n".join([f"{old.name} -> {new.name}", ""] + table
                            + ["", "FAIL" if failures else "PASS"] + [f"  {failure}" for failure in failures]))
            sys.exit(1 if failures else 0)
        sys.exit(0 if measure(arguments) else 1)
    except (Failed, subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        sys.exit(f"perf: {error}")


if __name__ == "__main__":
    main()
