#!/bin/bash
# 2.3 validation: does holding stale frames starve one of two displays when their links lose packets?
# Each stream has its own 20 Mbit/s link; a loss stalls that link 200 ms (TCP retransmission). Under the lock.
set -u
S=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/streamlab
W=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-encoder-quality
D=$W/tools/research/encoder-quality
cd $S && xcrun swiftc -O -swift-version 5 -module-cache-path $S/modcache $D/EncoderQualityBench.swift $S/IdleRefinement.swift $D/streamlab/main.swift -o $S/streamlab5 || exit 1
L=$S/streamlab5; T="--code $W/Shared/AdaptiveStreamingController.swift --doc $W/docs/performance/adaptive-streaming.md"
run() { "$L" "$@" $T --queue-depth 8 --link-kbps 20000 2>&1 | grep -E '^RESULT'; }
for pol in none stale; do
  P=(); [ $pol != none ] && P=(--policy $pol)
  for cap in 2 1; do
    for loss in 0 1 3; do
      run contention --cap $cap --seconds 8 --link-loss $loss ${P[@]+"${P[@]}"} --label s5-two-2560-loss$loss/$pol --stream 2560x1600@60:scroll:18000000 --stream 2560x1600@60:drag:18000000
    done
    run contention --cap $cap --seconds 8 --link-loss 1 ${P[@]+"${P[@]}"} --label s5-2732-plus-1920-loss1/$pol --stream 2732x2048@60:scroll:18000000 --stream 1920x1200@60:drag:12000000
  done
done
