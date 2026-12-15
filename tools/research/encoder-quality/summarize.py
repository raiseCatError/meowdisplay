#!/usr/bin/env python3
"""Summarizes EncoderQualityBench CSVs: one table per scene, one row per variant.

Columns: Mbit/s over the motion (keyframe excluded), keyframe KB, mean PSNR-Y, mean edge PSNR-Y and
edge PSNR-CbCr over the motion, mean SSIM-Y, edge PSNR-Y of the last moving frame (what stays on screen
when motion stops), the same after 1 and 8 re-encodes of that frame, the KB those 8 cost, and encode
latency p50/p95 (frame 0 excluded). Usage: summarize.py <dir with CSVs> [variant ...]
"""
import csv, glob, os, statistics, sys

def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(p * (len(xs) - 1))))] if xs else float("nan")

rows = {}
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.csv"))):
    for r in csv.DictReader(open(path)):
        rows.setdefault((r["label"], r["scene"]), []).append(r)
labels = sys.argv[2:] or sorted({k[0] for k in rows}, key=lambda l: (l != "base", l))
scenes = ["static", "type", "scroll", "drag", "video", "pan"]
for scene in scenes:
    print(f"\n#### {scene}\n")
    print("| variant | Mbit/s | key KB | PSNR-Y | edge Y | edge C | SSIM | last edge Y | +1 | +8 | 8 repeats KB | lat p50/p95 ms |")
    print("|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|")
    for label in labels:
        rs = rows.get((label, scene))
        if not rs:
            continue
        motion = [r for r in rs if r["phase"] == "motion"]
        rep = [r for r in rs if r["phase"] == "repeat"]
        f = lambda rr, k: [float(r[k]) for r in rr]
        later = motion[1:] or motion
        dur = {"type": 0.1}.get(scene, 1 / 60)
        mbps = sum(int(r["bytes"]) for r in motion[1:]) * 8 / (len(motion[1:]) * dur) / 1e6 if len(motion) > 1 else float("nan")
        key = int(motion[0]["bytes"]) / 1024
        last = float(motion[-1]["edge_psnr_y"])
        r1 = float(rep[0]["edge_psnr_y"]) if rep else float("nan")
        r8 = float(rep[-1]["edge_psnr_y"]) if rep else float("nan")
        repkb = sum(int(r["bytes"]) for r in rep) / 1024
        lat = f(rs[1:], "latency_ms")
        print(f"| {label} | {mbps:.1f} | {key:.0f} | {statistics.mean(f(later, 'psnr_y')):.2f} | {statistics.mean(f(later, 'edge_psnr_y')):.2f} | "
              f"{statistics.mean(f(later, 'edge_psnr_c')):.2f} | {statistics.mean(f(later, 'ssim_y')):.4f} | {last:.2f} | {r1:.2f} | {r8:.2f} | "
              f"{repkb:.0f} | {pct(lat, .5):.1f}/{pct(lat, .95):.1f} |")
