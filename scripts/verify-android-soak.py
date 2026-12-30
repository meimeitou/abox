"""Recompute Android responsiveness gates from the minute samples, without an emulator."""
import argparse
import json
import math
from itertools import groupby
from pathlib import Path
from statistics import median


def summarize(rows):
    samples = sorted(n for r in rows for n in r["latencies"])
    if not samples:
        raise ValueError("missing navigation samples")
    return {
        "activeSeconds": sum(r["durationMs"] for r in rows) / 1000,
        "clicks": len(samples),
        "medianMs": median(samples),
        "p95Ms": samples[math.ceil(0.95 * len(samples)) - 1],
        "maxMs": samples[-1],
        "rpc": sum(r["rpc"] for r in rows),
        "rpcFailures": sum(r["failed"] for r in rows),
        "batches": sum(r["batches"] for r in rows),
        "rssPeakMiB": round(max(r["rss"] for r in rows) / 2**20, 2),
        "anrSamples": sum(r["events"]["anr"] for r in rows),
        "crashSamples": sum(r["events"]["crash"] for r in rows),
    }


def verify(rows):
    results = []
    starts = set()
    for index, group in groupby(rows, lambda r: r["round"]):
        run = list(group)
        if index != len(results) + 1 or len(run) < 120:
            raise ValueError(f"round {index}: incomplete or out of order")
        for r in run:
            if (r["durationMs"] < 60000 or r["cycles"] != len(r["latencies"])
                    or r["cycles"] < 20 or r["batches"] <= 50 or r["peers"] < 2
                    or r["start"] in starts or min(r["latencies"]) < 0
                    or max(r["events"]["slowInputMs"], default=0) >= 5000):
                raise ValueError(f"round {index}: invalid or slow interval at {r['start']}")
            starts.add(r["start"])
        s = summarize(run)
        start = median(r["rss"] for r in run[10:30]) / 2**20
        end = median(r["rss"] for r in run[-20:]) / 2**20
        s.update(round=index, rssStartMiB=round(start, 2), rssEndMiB=round(end, 2))
        if (s["anrSamples"] or s["crashSamples"] or s["maxMs"] >= 5000
                or s["p95Ms"] >= 150 or s["rpc"] <= 1200 or s["rpcFailures"]
                or s["activeSeconds"] < 7200 or end - start >= 80):
            raise ValueError(f"round {index} failed: {s}")
        results.append(s)
    if len(results) != 5:
        raise ValueError("expected five consecutive rounds")
    return {"rounds": results, "overall": summarize(rows)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    with parser.parse_args().log.open() as stream:
        print(json.dumps(verify([json.loads(line) for line in stream]), indent=2))
