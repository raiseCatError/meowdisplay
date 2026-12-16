#!/bin/bash
# streamlab matrix 2: latency measured from the true capture time (the encode call can block the
# sender's queue), plus refinement variants. Run under the heavy-build lock.
set -u
S=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/streamlab
W=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-encoder-quality
L=$S/streamlab; T="--code $W/Shared/AdaptiveStreamingController.swift --doc $W/docs/performance/adaptive-streaming.md"
run() { "$L" "$@" $T 2>&1 | grep -E '^(RESULT|QUALITY)'; }
variants=("off:--refine 0" "default:--refine 1" "quiet300:--refine 1 --quiet 300" "repeats2:--refine 1 --repeats 2" "quiet300-repeats2:--refine 1 --quiet 300 --repeats 2" "guard:--refine 1 --policy guard")
which=${1:-all}
if [[ $which == all || $which == refine ]]; then
for cap in 1 2; do for p in type:120 type:180 type:250 type:400 burst:500:200 burst:500:1000; do for v in "${variants[@]}"; do
  run refine --pattern $p --cap $cap --seconds 10 --quality 1 --label "refine-2560/${v%%:*}" ${v#*:}
done; done; done
for cap in 1 2; do for p in type:180 burst:500:200; do for v in "${variants[@]}"; do
  run refine --pattern $p --cap $cap --seconds 10 --size 2732x2048 --label "refine-saturated/${v%%:*}" ${v#*:}
done; done; done
for lk in 2000:1500000 4000:3000000 6000:5000000; do for p in type:180 burst:500:1000; do for v in "${variants[@]}"; do
  run refine --pattern $p --cap 2 --seconds 10 --link-kbps ${lk%%:*} --bitrate ${lk##*:} --quality 1 --label "refine-link/${v%%:*}" ${v#*:}
done; done; done
fi
if [[ $which == all || $which == contention ]]; then
for cap in 2 1; do for pol in none completion; do
  run contention --cap $cap --policy $pol --seconds 6 --label two-extend/$pol --stream 2560x1600@60:scroll:18000000 --stream 2560x1600@60:drag:18000000
  run contention --cap $cap --policy $pol --seconds 6 --label ipadpro-plus-small/$pol --stream 2732x2048@60:scroll:18000000 --stream 1920x1200@60:drag:12000000
  run contention --cap $cap --policy $pol --seconds 6 --label three/$pol --stream 2560x1600@60:scroll:18000000 --stream 2388x1668@60:drag:18000000 --stream 1920x1200@60:video:12000000
  run contention --cap $cap --policy $pol --seconds 6 --label promotion-neighbour/$pol --stream 2560x1600@120:scroll:24000000 --stream 1920x1200@60:drag:12000000
done; done
fi
