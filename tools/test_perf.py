#!/usr/bin/env python3
"""Checks of rex perf: python3 tools/test_perf.py <rex> <bam> <chr:start-end>.

Use a locus with reads. Every report is written in a temporary folder, and the
source protection checks use stand-in files, so that even a broken check
cannot touch a real BAM or index.
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile


def main():
    rex, bam, locus = sys.argv[1:]
    with tempfile.TemporaryDirectory(prefix="rex-perf-test-") as directory:
        root = pathlib.Path(directory)

        def check(command, succeeds=True, contains="", env=None):
            result = subprocess.run(command, capture_output=True, text=True, timeout=300, env=env)
            assert result.returncode == (0 if succeeds else 1), result.stdout + result.stderr
            assert contains in result.stdout + result.stderr, result.stdout + result.stderr
            return result.stdout

        def perf(out, *options, env=None):
            check([rex, "perf", bam, "--out", str(out), "--loci", locus, "--iterations", "3", *options], env=env)
            report = json.loads((out / "perf.json").read_text())
            return report, {entry["name"]: entry for entry in report["metrics"]}

        name = f"request {locus}"
        report, found = perf(root / "requests", "--parts", "requests")
        reads = found[f"{name} rebuild reads"]["value"]
        assert reads > 0, "choose a locus with reads"
        assert found[f"{name} rebuild reads"]["gate"] == "exact"
        assert found[f"{name} rebuild median ms"]["gate"] == "time"
        assert found[f"{name} rebuild window bytes"]["gate"] == "bytes"
        assert found[f"{name} records"]["value"] >= reads
        assert f"{name} cached median ms" in found, "a native repeat must come from the window cache"
        assert report["environment"]["alleleMinimumQuality"] == "20"
        assert report["options"]["parts"] == ["requests"] and report["options"]["loci"] == [locus]
        assert len(report["samples"][f"{name} rebuild ms"]) == 3

        # Without the window cache, or with htslib, a repeat is built again
        # and holds the same reads.
        for setting in [{"REX_NATIVE_WINDOW_CACHE_MB": "0"}, {"REX_ENGINE": "htslib"}]:
            _, repeat = perf(root / "repeat", "--parts", "requests", env={**os.environ, **setting})
            assert f"{name} repeat (uncached) median ms" in repeat, setting
            assert repeat[f"{name} rebuild reads"]["value"] == reads, setting

        # The time profile: sorted, balanced stacks on every thread.
        profiles = json.loads((root / "requests" / "requests.speedscope.json").read_text())["profiles"]
        assert profiles and all(lane["events"] for lane in profiles)
        for lane in profiles:
            stack, previous = [], 0
            for event in lane["events"]:
                assert event["at"] >= previous
                previous = event["at"]
                if event["type"] == "O":
                    stack.append(event["frame"])
                else:
                    assert event["type"] == "C" and stack.pop() == event["frame"]
            assert not stack

        # The session, and the same session as a tour for the app.
        perf(root / "session", "--parts", "session", "--actions", "5")
        tour = (root / "session" / "session.tour").read_text().splitlines()
        assert tour[:2] == ["size 1600 1000", f"open {bam}"] and any(line.startswith("timed ") for line in tour)
        assert (root / "session" / "session.tsv").read_text().startswith("action\tcontig\tstart\tend\treads\tms\n")

        invalid = root / "invalid"
        for options, message in [(["--iterations", "2"], "at least 3"), (["--actions", "0"], "at least 1"),
                                 (["--regions", "1"], "at least 2"), (["--seed", "-1"], "invalid seed"),
                                 (["--parts", "requests,everything"], "unknown part"),
                                 (["--loci", "chr17:nowhere"], "invalid locus"), (["--alleles", "20"], "unknown option")]:
            check([rex, "perf", bam, "--out", str(invalid), *options], False, message)
        check([rex, "perf", bam], False, "usage")
        assert not invalid.exists(), "nothing is written before the options are sound"

        # No report may land on the source, its index or its reference, even
        # through a link, and the refusal comes before anything is opened.
        guarded = root / "guarded"
        guarded.mkdir()
        for file in ["perf.json", "requests.speedscope.json", "session.tsv", "session.tour"]:
            stand_in = guarded / file
            stand_in.write_bytes(b"sentinel")
            check([rex, "perf", str(stand_in), "--out", str(guarded)], False, "refused to write")
            check([rex, "perf", bam, "--out", str(guarded), "--index", str(stand_in)], False, "refused to write")
            check([rex, "perf", bam, "--out", str(guarded), "--reference", str(stand_in)], False, "refused to write")
            assert stand_in.read_bytes() == b"sentinel"
            stand_in.unlink()
        source = root / "source.bam"
        source.write_bytes(b"sentinel")
        (guarded / "perf.json").symlink_to(source)
        check([rex, "perf", str(source), "--out", str(guarded)], False, "refused to write")
        assert source.read_bytes() == b"sentinel"
        print("PASS rex perf report, cache modes, time profile, session tour, validation and source protection")


if __name__ == "__main__":
    main()
