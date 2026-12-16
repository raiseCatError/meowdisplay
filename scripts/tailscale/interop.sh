#!/bin/bash
# Interop check for the embedded Tailscale node: two real libtailscale nodes sign in to a local
# test control server (Tailscale's testcontrol, with a local DERP and STUN server, all on
# 127.0.0.1), connect through TailnetLoopbackBridge, reconnect and log out. No account, key or
# real tailnet; nothing leaves this Mac. See scripts/tailscale/interop/main.swift for the checks.
#
#   scripts/tailscale/interop.sh BUILD_DIR WORK_DIR
#
# BUILD_DIR is build-libtailscale.sh's output (with macos/ built); its Go toolchain and module
# cache are reused. WORK_DIR receives the control server's files, the node state and the binary.
set -euo pipefail

[[ $# -eq 2 ]] || { sed -n '2,10p' "$0" >&2; exit 2; }
build=$(cd "$1" && pwd)
work=$(mkdir -p "$2" && cd "$2" && pwd)
repo=$(cd "$(dirname "$0")/../.." && pwd)
framework="$build/macos/MeowTailnet.framework/MeowTailnet"
[[ -f "$framework" ]] || { echo "build $build first (macos)" >&2; exit 1; }
grep -q '^tags ts_omit_logtail' "$build/BUILD-INFO.txt" || { echo "the archive must be built without logtail" >&2; exit 1; }

export GOTOOLCHAIN=local GOENV=off GOPATH="$build/.work/gopath" GOMODCACHE="$build/.work/gopath/pkg/mod" \
  GOCACHE="$build/.work/gocache" GOFLAGS=-mod=readonly
export PATH="$(ls -d "$build"/.work/go*/go/bin | head -1):$PATH"

control_dir="$work/control"
rm -rf "$control_dir" "$work/state"
mkdir -p "$control_dir" "$work/state"
(cd "$repo/scripts/tailscale/interop/control" && go mod verify >/dev/null &&
  MEOW_CONTROL_DIR="$control_dir" go test -run TestServe -count=1 -timeout 11m . >"$work/control.log" 2>&1) &
control_pid=$!
trap 'touch "$control_dir/stop"; wait $control_pid 2>/dev/null || true' EXIT

# Built exactly as the apps use it: the interop binary does not link the framework, it loads it
# with TailnetLibrary (dlopen) once, as the apps do when the option is turned on.
xcrun swiftc -O -swift-version 6 -parse-as-library -module-cache-path "$work/module-cache" \
  "$repo/Shared/TailnetNode.swift" "$repo/Shared/TailnetEndpointFilter.swift" \
  "$repo/Shared/TailnetRelay.swift" "$repo/Shared/TailnetLibrary.swift" \
  "$repo/Shared/LibTailscaleNode.swift" "$repo/scripts/tailscale/interop/main.swift" -o "$work/interop"
if otool -L "$work/interop" | grep MeowTailnet >/dev/null; then
  echo "FAIL the interop binary links MeowTailnet: it must load it only when needed" >&2; exit 1
fi

# Up to 5 minutes: a cold Go build cache compiles Tailscale's test control server first. A server
# that exits fails at once (below).
for _ in $(seq 1 3000); do
  [[ -s "$control_dir/control-url" ]] && break
  kill -0 $control_pid 2>/dev/null || { cat "$work/control.log" >&2; exit 1; }
  sleep 0.1
done
[[ -s "$control_dir/control-url" ]] || { echo "control server did not start" >&2; exit 1; }

status=0
"$work/interop" "$(cat "$control_dir/control-url")" "$work/state" "$framework" 2>"$work/interop.stderr" | tee "$work/interop.stdout" ||
  status=$?
# The login URL can enroll a node until it is finished: it must never be printed or logged, also
# when a check failed.
if grep -q '/auth/' "$work/interop.stderr" "$work/interop.stdout"; then
  echo "FAIL the login URL reached the output ($(grep -c '/auth/' "$work/interop.stderr") lines on stderr)" >&2
  exit 1
fi
echo "ok   the login URL never reached the output ($(wc -l < "$work/interop.stderr" | tr -d ' ') lines on stderr)"
exit "$status"
