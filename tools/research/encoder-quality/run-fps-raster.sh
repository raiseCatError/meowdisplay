#!/bin/zsh
# FPS before raster, and the post-keyframe drops, at the low-bitrate floor (roadmap items 5 and 7).
# Usage: run-fps-raster.sh <output dir>. Scenes: scroll, drag (text moving at the same speed at 30
# and 60 fps: 30 fps shows every second source frame).
set -eu
here=${0:A:h}; repo=${here:h:h:h}; out=${1:?output dir}
mkdir -p "$out"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer}
xcrun swiftc -O -swift-version 5 -o "$out/eqbench" "$here/EncoderQualityBench.swift"
common=(--code "$repo/Shared/AdaptiveStreamingController.swift" --doc "$repo/docs/performance/adaptive-streaming.md" --repeats 0 --scenes scroll,drag)
bench() { local label=$1; shift; "$out/eqbench" --label "$label" --out "$out/$label.csv" "${common[@]}" "$@" 2>&1 | grep -E 'dropped|refused' | grep -v 'MaxFrameDelayCount\|PrioritizeEncoding' || true; }
for m in 3 4 6; do
  b=$((m * 1000000))
  bench full60-${m}M --bitrate $b
  bench r875-60-${m}M --bitrate $b --raster 0.875
  bench r075-60-${m}M --bitrate $b --raster 0.75
  bench full30-${m}M --bitrate $b --fps 30 --step 2
  bench r875-30-${m}M --bitrate $b --fps 30 --step 2 --raster 0.875
  # Keyframe budget: twice the bitrate for the keyframe and the 8 frames after it, or a 1 s rate cap.
  bench full60-${m}M-keyboost2x8 --bitrate $b --key-boost 2:8
  bench full60-${m}M-ratelimit1.5 --bitrate $b --rate-limit 1.5
done
