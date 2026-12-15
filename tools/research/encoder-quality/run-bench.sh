#!/bin/zsh
# Builds EncoderQualityBench and runs the variant matrix. Usage: run-bench.sh <output dir>
# Each run encodes six scenes (static, type, scroll, drag, video, pan) and writes one CSV.
set -eu
here=${0:A:h}; repo=${here:h:h:h}; out=${1:?output dir}
mkdir -p "$out"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer}
xcrun swiftc -O -swift-version 5 -o "$out/eqbench" "$here/EncoderQualityBench.swift"
common=(--code "$repo/Shared/AdaptiveStreamingController.swift" --doc "$repo/docs/performance/adaptive-streaming.md")
bench() { local label=$1; shift; "$out/eqbench" --label "$label" --out "$out/$label.csv" "${common[@]}" "$@"; }
# The sender today: HEVC, low-latency rate control (the rtvc encoder), 18 Mbit/s, 2560x1600.
bench base
# Without low-latency rate control (the AVE encoder), where the speed flag is honoured.
bench ave-speed --low-latency 0
bench ave-quality --low-latency 0 --speed 0
bench h264 --codec h264
bench hevc422 --422 1
bench aq0 --spatial-aq 0
bench maxqp32 --max-qp 32
# Rate and raster ladder: same bandwidth, full raster versus 0.75.
for b in 6000000 10000000; do bench base-$((b / 1000000))M --bitrate $b; done
bench r075-6M --bitrate 6000000 --raster 0.75
bench r075-10M --bitrate 10000000 --raster 0.75
# Resolutions at the same rate.
bench size-1920 --size 1920x1200
bench size-2732 --size 2732x2048
