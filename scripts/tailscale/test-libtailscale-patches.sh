#!/bin/bash
# Runs libtailscale's own tests and MeowDisplay's descriptor-ownership regression tests against
# the patched tree that build-libtailscale.sh exported (OUT_DIR/.work/patched). Run it after a
# build; it uses the same pinned Go toolchain and module cache, offline.
#
#   scripts/tailscale/test-libtailscale-patches.sh OUT_DIR
#
# The regression tests (patches/test/) fail on the unpatched pin: the cleanup of a connection
# whose descriptor number was reused is skipped (R-007 A2), and a descriptor received with a
# truncated accept record leaks (R-007 A7), and a listener whose number C reused before its
# teardown keeps its Go-side socket open (R-008). Measured 2026-12-06.
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '2,8p' "$0" >&2; exit 2; }
out=$(cd "$1" && pwd)
work="$out/.work"
patched="$work/patched"
here=$(cd "$(dirname "$0")" && pwd)
[[ -f "$patched/tailscale.go" ]] || { echo "build into $out first" >&2; exit 1; }
for p in 0001-fd-ownership.patch 0002-listener-cleanup.patch; do
  grep -q "^patch $p " "$out/BUILD-INFO.txt" || { echo "$out was built without $p" >&2; exit 1; }
done

export GOTOOLCHAIN=local GOENV=off GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" \
  GOCACHE="$work/gocache" GOPROXY=off GOFLAGS=-mod=readonly
export PATH="$(ls -d "$work"/go*/go/bin | head -1):$PATH"
overlay="$work/test-overlay.json"
printf '{"Replace":{"%s":"%s","%s":"%s"}}\n' \
  "$patched/meow_fdtest_hooks.go" "$here/patches/test/meow_fdtest_hooks.go" \
  "$patched/meow_fd_ownership_test.go" "$here/patches/test/meow_fd_ownership_test.go" > "$overlay"
# The regression tests must run, not skip: -v output is checked for each by name.
log="$work/patch-tests.log"
(cd "$patched" && CGO_ENABLED=1 go test -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=1 -v . ) >"$log" 2>&1 ||
  { grep -E '^(--- FAIL|FAIL)|_test\.go:[0-9]+:|\.go:[0-9]+:[0-9]+: ' "$log" | head -40 >&2
    grep -q '\[build failed\]' "$log" && tail -40 "$log" >&2
    echo "libtailscale tests failed ($log)" >&2; exit 1; }
for t in TestReusedDescriptorNumberStillCleansUpTheEarlierConnection TestSplitRecordIsAcceptedWithItsDescriptor \
  TestTruncatedRecordClosesTheReceivedDescriptor TestConnCleanupAfterFDReuse TestRecvAcceptRecordSplitRead \
  TestRecvAcceptRecordEINTR TestRecvAcceptRecordClosesFdsOnError TestConn TestGetRemoteAddr \
  TestAListenerWhoseNumberWasReusedStillClosesItsSocket; do
  grep -q "^--- PASS: $t " "$log" || { echo "$t did not pass (skipped or missing; $log)" >&2; exit 1; }
done
echo "ok libtailscale tests with the patch: $(grep -c '^--- PASS' "$log") passed"
