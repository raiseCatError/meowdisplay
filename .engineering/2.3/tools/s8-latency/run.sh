#!/bin/bash
# run.sh WORKTREE LABEL KBPS_SHAPE DELAY_MS QUEUE_KB -- then lines of "ROUTE GATE PRIORITY SECONDS STREAMS OFFERED_KBPS" on stdin
set -euo pipefail
R=/Volumes/T7Tmp/ai-dev/scratch/23-mission/s8/repro
B=/Volumes/T7Tmp/ai-dev/scratch/23-mission/s6/ts-build
W=$1; label=$2; TS=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-owner-qa-3576db03
export MEOW_SHAPE_KBPS=$3 MEOW_SHAPE_DELAY_MS=$4 MEOW_SHAPE_QUEUE_KB=$5
work=$R/work-$label; rm -rf "$work"; mkdir -p "$work/control"
export GOTOOLCHAIN=local GOENV=off GOPATH="$B/.work/gopath" GOMODCACHE="$B/.work/gopath/pkg/mod" GOCACHE="$B/.work/gocache" GOFLAGS=-mod=readonly
export PATH="$B/.work/go1.27.4/go/bin:$PATH"
xcrun swiftc -O -swift-version 6 -parse-as-library -module-cache-path "$R/modcache" \
  "$TS/Shared/TailnetNode.swift" "$TS/Shared/TailnetRelay.swift" "$R/probe/TailnetLibrary-harness.swift" "$TS/Shared/LibTailscaleNode.swift" \
  "$W/Shared/StreamingPriority.swift" "$W/Shared/VideoDeliveryWindow.swift" "$R/probe/main.swift" -o "$work/probe" 2>&1 | grep -E 'error' && exit 1 || true
(cd $R/control && MEOW_CONTROL_DIR="$work/control" go test -v -run TestServe -count=1 -timeout 16m . >"$work/control.log" 2>&1) &
cpid=$!
trap 'touch "$work/control/stop"; wait $cpid 2>/dev/null || true' EXIT
for _ in $(seq 1 900); do [[ -s "$work/control/control-url" ]] && break; sleep 0.1; done
url=$(cat "$work/control/control-url")
while read -r route gate prio secs streams offered; do
  [[ -z "$route" ]] && continue
  rm -rf "$work/state"; mkdir -p "$work/state"
  TS_DEBUG_ALWAYS_USE_DERP=1 MEOW_STEPS="${MEOW_STEPS:-}" timeout 300 "$work/probe" "$url" "$work/state" "$B/macos/MeowTailnet.framework/MeowTailnet" \
    "$route" "$gate" "$prio" "$secs" "$streams" "$offered" 2>>"$work/probe.stderr" | grep -v '/auth/' || echo "probe failed: $route $gate $prio"
done
