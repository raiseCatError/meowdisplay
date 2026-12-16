#!/bin/bash
# Contention, round 4: does holding stale frames bound the backlog that blocking encodes build up, and does
# retrying a held frame on encode completion restore Latency Priority fps? Queue depth 8, under the lock.
set -u
S=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/streamlab
W=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-encoder-quality
D=$W/tools/research/encoder-quality
cd $S && xcrun swiftc -O -swift-version 5 -module-cache-path $S/modcache $D/EncoderQualityBench.swift $S/IdleRefinement.swift $D/streamlab/main.swift -o $S/streamlab4 || exit 1
L=$S/streamlab4; T="--code $W/Shared/AdaptiveStreamingController.swift --doc $W/docs/performance/adaptive-streaming.md"
run() { "$L" "$@" $T --queue-depth 8 2>&1 | grep -E '^RESULT'; }
for pol in none stale completion stale,completion; do
  P=(); [ $pol != none ] && P=(--policy $pol)
  for cap in 2 1; do
    run contention --cap $cap --seconds 8 ${P[@]+"${P[@]}"} --label c4-two-2560/$pol --stream 2560x1600@60:scroll:18000000 --stream 2560x1600@60:drag:18000000
    run contention --cap $cap --seconds 8 ${P[@]+"${P[@]}"} --label c4-three/$pol --stream 2560x1600@60:scroll:18000000 --stream 2388x1668@60:drag:18000000 --stream 1920x1200@60:video:12000000
    run contention --cap $cap --seconds 8 ${P[@]+"${P[@]}"} --label c4-2732-plus-1920/$pol --stream 2732x2048@60:scroll:18000000 --stream 1920x1200@60:drag:12000000
    run contention --cap $cap --seconds 8 ${P[@]+"${P[@]}"} --label c4-2560at120/$pol --stream 2560x1600@120:scroll:24000000
  done
done
