"""Compare two Release CLIs against one unchanged index in fresh processes."""
import argparse
import math
from pathlib import Path
import re
import statistics
import subprocess
import time


def run(binary, query, db):
    start = time.perf_counter_ns()
    output = subprocess.check_output(
        [binary, "search", query, "--db", db, "--limit", "20"], text=True
    )
    elapsed = (time.perf_counter_ns() - start) / 1_000_000
    rows, summary = output.rstrip("\n").rsplit("total=", 1)
    match = re.fullmatch(r"(\d+) elapsed=[\d.]+ms", summary)
    if not match:
        raise ValueError("Unexpected CLI search summary")
    return elapsed, (rows, int(match.group(1)))


def compare(binaries, query, db, runs):
    samples = [[], []]
    expected = None
    for pair in range(runs + 1):
        for index in ([0, 1] if pair % 2 == 0 else [1, 0]):
            elapsed, result = run(binaries[index], query, db)
            if expected is not None and result != expected:
                raise ValueError(f"Result count, scores or top rows changed for {query!r}")
            expected = result
            if pair:  # Warm the filesystem cache, never reuse a process.
                samples[index].append(elapsed)
    medians = [statistics.median(group) for group in samples]
    p95 = [sorted(group)[math.ceil(0.95 * runs) - 1] for group in samples]
    print(f"{query!r}\t{expected[1]}\t{medians[0]:.2f}\t{medians[1]:.2f}"
          f"\t{p95[0]:.2f}\t{p95[1]:.2f}\t{medians[0] / medians[1]:.2f}x", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("baseline", "candidate", "db"):
        parser.add_argument("--" + flag, type=Path, required=True)
    parser.add_argument("--runs", type=int, default=15)
    parser.add_argument("--query", action="append")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    print("query\thits\told_p50_ms\tnew_p50_ms\told_p95_ms\tnew_p95_ms\tspeedup")
    for query in args.query or ["", "readme", "wd", "file:wd", "wd ext:md", "项目"]:
        compare([args.baseline.resolve(), args.candidate.resolve()], query, args.db, args.runs)
