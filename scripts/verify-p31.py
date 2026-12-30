"""Validate P31's five consecutive two-hour Android stress runs."""
import argparse
import json
import runpy
from pathlib import Path

def check(path):
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    report = runpy.run_path(str(Path(__file__).with_name("verify-android-soak.py")))["verify"](rows)
    failures = []
    for run in report["rounds"]:
        spikes = [
            dict(windowStart=row["start"], index=i, ms=ms)
            for row in rows if row["round"] == run["round"]
            for i, ms in enumerate(row["latencies"]) if ms > 500
        ]
        run["over500"] = spikes
        if len(spikes) * 1000 > run["clicks"]:
            failures.append(f"round {run['round']} over 0.1% above 500 ms")
        if run["maxMs"] >= 1000:
            failures.append(f"round {run['round']} click reached 1 second")
        for metric, ceiling in (("p95Ms", 80), ("rssPeakMiB", 550)):
            if run[metric] > ceiling:
                failures.append(f"round {run['round']} {metric}={run[metric]} > {ceiling}")
    if report["overall"]["clicks"] < 10000:
        failures.append("less than 10000 clicks")
    if rows[0]["latencies"][0] > 300:
        failures.append("first task view exceeded 300 ms")
    for row in rows:
        if row.get("messages") != 500000 or row.get("plans", 0) < 50:
            failures.append("missing workload")
            break
    report["failures"] = failures
    return report

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    result = check(parser.parse_args().log)
    print(json.dumps(result, indent=2))
    raise SystemExit(bool(result["failures"]))
