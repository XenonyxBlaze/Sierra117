#!/usr/bin/env python3
"""Summarize and optionally gate Halo 3 Metal perf_latest.tsv telemetry."""

import argparse
import csv
import os
import sys


def main() -> int:
    ap = argparse.ArgumentParser(description="Summarize Halo 3 performance telemetry TSV")
    ap.add_argument(
        "tsv",
        nargs="?",
        default=os.path.expanduser("~/Library/Application Support/halo3/perf_latest.tsv"),
        help="Path to perf_latest.tsv",
    )
    ap.add_argument("--min-avg-fps", type=float, default=None, help="Fail if avg FPS is below threshold")
    ap.add_argument("--max-worst-ms", type=float, default=None, help="Fail if worst frame ms exceeds threshold")
    ap.add_argument("--max-hitches", type=int, default=None, help="Fail if total hitches (>=100ms) exceed threshold")
    args = ap.parse_args()

    if not os.path.exists(args.tsv):
        print(f"FAIL: missing telemetry file: {args.tsv}", file=sys.stderr)
        return 1

    rows = []
    with open(args.tsv, "r", newline="") as f:
        reader = csv.DictReader(f, delimiter="\t")
        for r in reader:
            rows.append(r)

    if not rows:
        print(f"FAIL: empty telemetry file: {args.tsv}", file=sys.stderr)
        return 1

    fps = [float(r["fps"]) for r in rows]
    avg_ms = [float(r["avg_ms"]) for r in rows]
    p99_ms = [float(r["p99_ms"]) for r in rows]
    worst_ms = [float(r["worst_ms"]) for r in rows]
    gpu_ms = [float(r["gpu_ms"]) for r in rows]
    cpu_pct = [float(r["cpu_pct"]) for r in rows]
    rss_mb = [int(r["rss_mb"]) for r in rows]
    vram_mb = [int(r["vram_mb"]) for r in rows]
    pso_delta = [int(r["pso_delta"]) for r in rows]
    hitches = [int(r["hitches"]) for r in rows]

    mean_fps = sum(fps) / len(fps)
    min_fps = min(fps)
    max_fps = max(fps)
    mean_avg_ms = sum(avg_ms) / len(avg_ms)
    max_p99 = max(p99_ms)
    max_worst = max(worst_ms)
    mean_gpu = sum(gpu_ms) / len(gpu_ms)
    max_gpu = max(gpu_ms)
    mean_cpu = sum(cpu_pct) / len(cpu_pct)
    max_cpu = max(cpu_pct)
    max_rss = max(rss_mb)
    max_vram = max(vram_mb)
    total_pso = sum(pso_delta)
    total_hitches = sum(hitches)

    print(
        f"[perf_summary] samples={len(rows)}s | "
        f"FPS avg={mean_fps:.1f} min={min_fps:.1f} max={max_fps:.1f} | "
        f"frame avg={mean_avg_ms:.1f}ms p99_max={max_p99:.1f}ms worst={max_worst:.1f}ms | "
        f"GPU avg={mean_gpu:.1f}ms max={max_gpu:.1f}ms | "
        f"CPU avg={mean_cpu:.0f}% max={max_cpu:.0f}% | "
        f"RAM max={max_rss}MB | VRAM max={max_vram}MB | "
        f"PSO +{total_pso} | hitches(>=100ms)={total_hitches}"
    )

    failed = False
    if args.min_avg_fps is not None and mean_fps < args.min_avg_fps:
        print(f"FAIL: avg FPS {mean_fps:.2f} < {args.min_avg_fps:.2f}", file=sys.stderr)
        failed = True
    if args.max_worst_ms is not None and max_worst > args.max_worst_ms:
        print(f"FAIL: worst frame {max_worst:.1f}ms > {args.max_worst_ms:.1f}ms", file=sys.stderr)
        failed = True
    if args.max_hitches is not None and total_hitches > args.max_hitches:
        print(f"FAIL: hitches {total_hitches} > {args.max_hitches}", file=sys.stderr)
        failed = True

    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
