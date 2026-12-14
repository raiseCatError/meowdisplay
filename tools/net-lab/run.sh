#!/bin/bash
# net-lab: streaming experiments over the apps' real built-in Tailscale path, on this Mac, with no
# device. Two libtailscale nodes sign in to scripts/tailscale/interop's local control server (DERP
# and STUN on 127.0.0.1, no account, nothing leaves this Mac); the DERP relay sits behind a shaped
# link. The production Shared files are taken from git refs, so any commit can be compared.
#
#   tools/net-lab/run.sh REF LABEL KBPS DELAY_MS QUEUE_KB < cases
#   case lines: ROUTE(tailnet|tcp) GATE(legacy|window) PRIORITY(latency|balanced|smooth) SECONDS STREAMS OFFERED_KBPS
#
# Environment: NETLAB_FRAMEWORK (a macOS MeowTailnet.framework, e.g. inside a built MeowDisplay
# Dev.app), NETLAB_GOROOT, NETLAB_GOPATH (holds the module cache: scripts/tailscale/build-libtailscale.sh's
# .work/gopath), NETLAB_WORK (scratch; T7 on the owner's Mac). Optional: MEOW_STEPS ("10:4000,15:pause8000"),
# MEOW_SHAPE_JITTER ("every:min:max" ms radio sleeps), MEOW_SHAPE_SEED, MEOW_TRACE=1 (window state every
# 250 ms on probe.stderr), NETLAB_ARMED=1 (window armed from the first frame). Offline: GOPROXY=off.
set -euo pipefail
ref=$1 label=$2
export MEOW_SHAPE_KBPS=$3 MEOW_SHAPE_DELAY_MS=$4 MEOW_SHAPE_QUEUE_KB=$5
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
: "${NETLAB_FRAMEWORK:?}" "${NETLAB_GOROOT:?}" "${NETLAB_GOPATH:?}" "${NETLAB_WORK:?}"
work="$NETLAB_WORK/$label"; rm -rf "$work"; mkdir -p "$work/src" "$work/control"
export GOTOOLCHAIN=local GOENV=off GOPROXY=off GOFLAGS=-mod=readonly GOPATH="$NETLAB_GOPATH" \
  GOMODCACHE="$NETLAB_GOPATH/pkg/mod" GOCACHE="$NETLAB_WORK/gocache" PATH="$NETLAB_GOROOT/bin:$PATH"
# The delivery window under test comes from REF; the Tailscale path from NETLAB_TAILNET_REF (default HEAD),
# since window fixes can sit on branches that predate the embedded node.
tailnet_ref=${NETLAB_TAILNET_REF:-HEAD}
for f in StreamingPriority VideoDeliveryWindow; do git -C "$repo" show "$ref:Shared/$f.swift" >"$work/src/$f.swift"; done
for f in TailnetNode TailnetRelay TailnetLibrary LibTailscaleNode; do
  git -C "$repo" show "$tailnet_ref:Shared/$f.swift" >"$work/src/$f.swift"
done
# TailnetNode uses TailnetEndpointFilter from #399 on; older refs have neither.
if git -C "$repo" cat-file -e "$tailnet_ref:Shared/TailnetEndpointFilter.swift" 2>/dev/null; then
  git -C "$repo" show "$tailnet_ref:Shared/TailnetEndpointFilter.swift" >"$work/src/TailnetEndpointFilter.swift"
fi
# The one change to production code: keep TS_DEBUG_ALWAYS_USE_DERP (the library strips TS_ variables),
# so every byte goes through the shaped DERP relay. Fails loudly if that line ever changes.
python3 -I - "$work/src/TailnetLibrary.swift" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = 'if pair.hasPrefix("TS_"), let name'
assert s.count(old) == 1, "TailnetLibrary.swift changed: update tools/net-lab/run.sh"
open(p, "w").write(s.replace(old, 'if pair.hasPrefix("TS_"), !pair.hasPrefix("TS_DEBUG_ALWAYS_USE_DERP="), let name'))
PY
# NETLAB_ARMED=1: the window is armed from the first frame, as by a receiver hello carrying "vr".
armed=(); [[ "${NETLAB_ARMED:-}" == 1 ]] && armed=(-D NETLAB_ARMED)
xcrun swiftc -O -swift-version 6 -parse-as-library -module-cache-path "$NETLAB_WORK/modcache" ${armed[@]+"${armed[@]}"} \
  "$work"/src/*.swift "$repo/tools/net-lab/probe/main.swift" -o "$work/probe" 2>"$work/build.log" ||
  { grep error "$work/build.log" >&2; exit 1; }
(cd "$repo/scripts/tailscale/interop/control" && MEOW_CONTROL_DIR="$work/control" \
  go test -run TestServe -count=1 -timeout 30m . >"$work/control.log" 2>&1) &
cpid=$!
trap 'touch "$work/control/stop"; wait $cpid 2>/dev/null || true' EXIT
for _ in $(seq 1 1800); do [[ -s "$work/control/control-url" ]] && break; sleep 0.1; done
url=$(cat "$work/control/control-url")
echo "# window $(git -C "$repo" rev-parse --short "$ref") tailnet $(git -C "$repo" rev-parse --short "$tailnet_ref") shape ${3}kbps ${4}ms ${5}KB steps=${MEOW_STEPS:-} jitter=${MEOW_SHAPE_JITTER:-}"
while read -r route gate prio secs streams offered; do
  [[ -z "$route" || "$route" == \#* ]] && continue
  rm -rf "$work/state"; mkdir -p "$work/state"
  # perl's alarm, not GNU timeout: stock macOS (the hosted runners) has no `timeout`.
  TS_DEBUG_ALWAYS_USE_DERP=1 perl -e 'alarm shift; exec @ARGV or die "exec: $!\n"' 600 "$work/probe" "$url" "$work/state" "$NETLAB_FRAMEWORK" \
    "$route" "$gate" "$prio" "$secs" "$streams" "$offered" 2>>"$work/probe.stderr" | grep -v '/auth/' ||
    echo "probe failed: $route $gate $prio"
done
