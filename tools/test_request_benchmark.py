#!/usr/bin/env python3
"""Integration checks: python3 tools/test_request_benchmark.py <rex> <bam> <locus>.
Use a nonempty region; all reports live in a temporary directory.
"""
import copy
import json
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

        def run(options, succeeds=True, contains=""):
            result = subprocess.run(base + options, capture_output=True, text=True)
            assert (result.returncode == 0) == succeeds, result.stdout + result.stderr
            assert contains in result.stdout + result.stderr, result.stdout + result.stderr

        run(["--out", str(baseline), "--flamegraph", str(trace)])
        original = json.loads(baseline.read_text())
        assert original["measurements"][0]["reads"] > 0, "choose a nonempty region"
        run(["--out", str(output), "--baseline", str(baseline), "--tolerance", "1000"], contains="PASS")
        # The trace must contain sorted, balanced event stacks on every thread.
        for lane in json.loads(trace.read_text())["profiles"]:
            stack, previous = [], 0
            for event in lane["events"]:
                assert event["at"] >= previous
                previous = event["at"]
                if event["type"] == "O":
                    stack.append(event["frame"])
                else:
                    assert stack.pop() == event["frame"]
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
        # Protected source outputs must be refused before they are opened.
        for target in [bam, bam + ".bai"]:
            run(["--out", target], False, "refused to write")
            run(["--out", str(output), "--flamegraph", target], False, "refused to write")
        run(["--out", str(baseline), "--baseline", str(baseline)], False, "refused to write")
        run(["--out", str(output), "--flamegraph", str(output)], False, "refused to write")
        run(["--out", str(output), "--iterations", "0"], False, "at least 3")
        print("PASS benchmark export, baseline gates, validation and source protection")


if __name__ == "__main__":
    main()
