#!/usr/bin/env python3
"""Integration checks: python3 tools/test_request_benchmark.py <rex> <bam> <locus>.
Use a nonempty region; all reports live in a temporary directory.
"""
import copy
import json
import os
import statistics
import pathlib
import subprocess
import sys
import tempfile


def main():
    rex, bam, locus = sys.argv[1:]
    with tempfile.TemporaryDirectory(prefix="rex-benchmark-test-") as directory:
        root = pathlib.Path(directory)
        baseline = root / "baseline.json"
        output = root / "current.json"
        trace = root / "trace.json"
        base = [rex, "benchmark", bam, locus, "--iterations", "3", "--warmup", "1"]

        def check(command, succeeds=True, contains="", env=None):
            result = subprocess.run(command, capture_output=True, text=True, timeout=90, env=env)
            assert result.returncode == (0 if succeeds else 1), result.stdout + result.stderr
            assert contains in result.stdout + result.stderr, result.stdout + result.stderr
            return result.stdout

        def run(options, *args, **kwargs):
            return check(base + options, *args, **kwargs)

        run(["--out", str(baseline), "--flamegraph", str(trace)])
        original = json.loads(baseline.read_text())
        assert original["measurements"][0]["reads"] > 0, "choose a nonempty region"
        run(["--out", str(output), "--baseline", str(baseline), "--tolerance", "1000"], contains="PASS")
        assert original["version"] == 2
        assert original["measurements"][0]["mode"] == "rebuild"
        assert len(original["measurements"]) == 2
        for settings in [{"REX_NATIVE_WINDOW_CACHE_MB": "0"}, {"REX_ENGINE": "htslib"}]:
            run(["--out", str(output)], env={**os.environ, **settings})
            repeat = json.loads(output.read_text())["measurements"][1]
            assert repeat["mode"] == "repeat (uncached)"
            assert repeat["reads"] == original["measurements"][0]["reads"]

        summary = run(["--out", str(output), "--iterations", "4", "--downsample", "100"])
        thinned = json.loads(output.read_text())
        assert thinned["environment"]["downsampleDepth"] == "100"
        for sample in thinned["measurements"]:
            assert sample["reads"] <= original["measurements"][0]["reads"]
            assert f'median {statistics.median(sample["milliseconds"]):.3f} ms' in summary
            assert f'p95 {max(sample["milliseconds"]):.3f} ms' in summary
        run(["--out", str(output), "--downsample", "100", "--baseline", str(baseline)], False, "differs")
        run(["--out", str(output), "--alleles", "20"])
        counted = json.loads(output.read_text())
        assert counted["environment"]["alleleMinimumQuality"] == "20"
        for old, new in zip(original["measurements"], counted["measurements"]):
            assert old["reads"] == new["reads"] and new["windowBytes"] > old["windowBytes"]
        run(["--out", str(output), "--alleles", "20", "--baseline", str(baseline)], False, "differs")
        run(["--out", str(output), "--alleles", "255"], False, "quality")
        # The trace must contain sorted, balanced event stacks on every thread.
        profiles = json.loads(trace.read_text())["profiles"]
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

        altered = root / "altered.json"
        for field, expected in [("reads", "read count changed"), ("windowBytes", "window bytes")]:
            changed = copy.deepcopy(original)
            changed["measurements"][0][field] = 0
            altered.write_text(json.dumps(changed))
            run(["--out", str(output), "--baseline", str(altered)], False, expected)
        changed = copy.deepcopy(original)
        changed["environment"]["engine"] = "different"
        altered.write_text(json.dumps(changed))
        run(["--out", str(output), "--baseline", str(altered)], False, "differs")
        changed = copy.deepcopy(original)
        changed["measurements"][0]["milliseconds"] = []
        altered.write_text(json.dumps(changed))
        run(["--out", str(output), "--baseline", str(altered)], False, "differs")
        # Zero the baseline latency to exercise the failure gate on a large region.
        if min(original["measurements"][0]["milliseconds"]) > 0.4:
            changed = copy.deepcopy(original)
            changed["measurements"][0]["milliseconds"] = [0] * 3
            altered.write_text(json.dumps(changed))
            run(["--out", str(output), "--baseline", str(altered)], False, "median ms")
        # Use disposable sentinels so even a broken check cannot damage a real fixture.
        source = root / "protected.bam"
        for target in [source, root / "protected.bam.bai", root / "protected.csi"]:
            target.write_bytes(b"sentinel")
            command = [rex, "benchmark", str(source), locus]
            check(command + ["--out", str(target)], False, "refused to write")
            check(command + ["--out", str(output), "--flamegraph", str(target)], False, "refused to write")
            for option in ["--out", "--tour"]:
                check([rex, "session1", str(source), option, str(target)], False, "refused to write")
            assert target.read_bytes() == b"sentinel"
        check([rex, "session1", bam, "--out", str(output), "--tour", str(output)], False, "refused to write")
        for command in ["session", "session1"]:
            for option, value in [("--actions", "-1"), ("--pause", "nan"), ("--seed", "-1")]:
                check([rex, command, bam, option, value], False, "invalid")
        for option, value in [("--step", "1"), ("--hz", "0"), ("--runs", "0"), ("--rest", "nan")]:
            check([rex, "zoombench", bam, locus, option, value], False, "usage")
        for option, value in [("--downsample", "0"), ("--tolerance", "1e300"), ("--warmup", "-1")]:
            run(["--out", str(output), option, value], False)
        run(["--out", str(baseline), "--baseline", str(baseline)], False, "refused to write")
        run(["--out", str(output), "--flamegraph", str(output)], False, "refused to write")
        run(["--out", str(output), "--iterations", "0"], False, "at least 3")
        print("PASS benchmark export, baseline gates, validation and source protection")


if __name__ == "__main__":
    main()
