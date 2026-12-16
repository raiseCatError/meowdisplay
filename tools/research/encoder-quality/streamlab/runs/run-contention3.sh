#!/bin/bash
# Contention with ScreenCaptureKit's bounded delivery (queueDepth 8, as MacSender): what each stream
# really gets when the encoder is oversubscribed. Latency from true capture time. Under the lock.
set -u
S=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/streamlab
W=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-encoder-quality
D=$W/tools/research/encoder-quality
cd $S && xcrun swiftc -O -swift-version 5 -module-cache-path $S/modcache $D/EncoderQualityBench.swift $S/IdleRefinement.swift $D/streamlab/main.swift -o $S/streamlab3c || exit 1
L=$S/streamlab3c; T="--code $W/Shared/AdaptiveStreamingController.swift --doc $W/docs/performance/adaptive-streaming.md"
run() { "$L" "$@" $T --queue-depth 8 2>&1 | grep -E '^RESULT'; }
for cap in 2 1; do
  run contention --cap $cap --seconds 8 --label c3-two-2560 --stream 2560x1600@60:scroll:18000000 --stream 2560x1600@60:drag:18000000
  run contention --cap $cap --seconds 8 --label c3-two-1920 --stream 1920x1200@60:scroll:12000000 --stream 1920x1200@60:drag:12000000
  run contention --cap $cap --seconds 8 --label c3-2732-plus-1920 --stream 2732x2048@60:scroll:18000000 --stream 1920x1200@60:drag:12000000
  run contention --cap $cap --seconds 8 --label c3-three --stream 2560x1600@60:scroll:18000000 --stream 2388x1668@60:drag:18000000 --stream 1920x1200@60:video:12000000
  run contention --cap $cap --seconds 8 --label c3-2560at120 --stream 2560x1600@120:scroll:24000000
  run contention --cap $cap --seconds 8 --label c3-phone-plus-ipad --stream 2556x1179@60:scroll:12000000 --stream 2388x1668@60:drag:18000000
done
