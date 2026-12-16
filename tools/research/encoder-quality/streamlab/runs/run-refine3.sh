#!/bin/bash
# Refinement round 3: a longer quiet period, fewer repeats, and refine encodes submitted from their own
# queue (`refinethread`), against the refine-off baseline. Latency from true capture time. Under the lock.
set -u
S=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/streamlab
W=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-encoder-quality
D=$W/tools/research/encoder-quality
cd $S && xcrun swiftc -O -swift-version 5 -module-cache-path $S/modcache $D/EncoderQualityBench.swift $S/IdleRefinement.swift $D/streamlab/main.swift -o $S/streamlab3 || exit 1
L=$S/streamlab3; T="--code $W/Shared/AdaptiveStreamingController.swift --doc $W/docs/performance/adaptive-streaming.md"
run() { "$L" "$@" $T 2>&1 | grep -E '^(RESULT|QUALITY)'; }
variants=("off:--refine 0" "default:--refine 1" "default-thread:--refine 1 --policy refinethread"
  "quiet600-r1:--refine 1 --quiet 600 --repeats 1" "quiet600-r2:--refine 1 --quiet 600 --repeats 2"
  "quiet600-r2-thread:--refine 1 --quiet 600 --repeats 2 --policy refinethread")
for size in 2560x1600 1920x1200; do for cap in 1 2; do for p in type:180 type:400 type:700 burst:500:200; do for v in "${variants[@]}"; do
  run refine --pattern $p --cap $cap --seconds 10 --size $size --quality 1 --label "r3-$size/${v%%:*}" ${v#*:}
done; done; done; done
# Slow links: refinement must not queue behind bytes on the link. Longer runs for more still periods.
lvariants=("off:--refine 0" "quiet300-r2:--refine 1 --quiet 300 --repeats 2"
  "quiet300-r2-linkidle:--refine 1 --quiet 300 --repeats 2 --policy linkidle"
  "quiet600-r2-linkidle:--refine 1 --quiet 600 --repeats 2 --policy linkidle")
for lk in 2000:1500000 4000:3000000 6000:5000000; do for p in type:180 burst:500:1000; do for v in "${lvariants[@]}"; do
  run refine --pattern $p --cap 2 --seconds 20 --link-kbps ${lk%%:*} --bitrate ${lk##*:} --quality 1 --label "r3-link/${v%%:*}" ${v#*:}
done; done; done
