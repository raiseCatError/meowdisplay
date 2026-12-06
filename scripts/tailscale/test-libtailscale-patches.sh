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
#
# Upstream's end-to-end TestGetRemoteAddr (three tsnet nodes, 200 connections) is flaky on the
# unpatched pin too, and more often with our patches: "conn N: short read: 0" (an accepted
# connection at EOF before the client's bytes) in 8 of 100 runs unpatched and 22 of 100 patched
# (local, 2026-12-06; open finding R-009 in the 2.3 records, a gate for shipping). It runs on its
# own: that failure is retried up to three times, each attempt's log kept; any other failure, or
# three in a row, fails the step.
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
flaky='^TestGetRemoteAddr$'
(cd "$patched" && CGO_ENABLED=1 go test -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=1 -v -skip "$flaky" . ) >"$log" 2>&1 ||
  { # Test failures (t.Fatal from any .go file, tsnetctest's included) and compiler errors.
    grep -E '^(--- FAIL|FAIL)|^ +[A-Za-z0-9_]+\.go:[0-9]+: |\.go:[0-9]+:[0-9]+: ' "$log" | head -40 >&2
    grep -q '\[build failed\]' "$log" && tail -40 "$log" >&2
    echo "libtailscale tests failed ($log)" >&2; exit 1; }
for t in TestReusedDescriptorNumberStillCleansUpTheEarlierConnection TestSplitRecordIsAcceptedWithItsDescriptor \
  TestTruncatedRecordClosesTheReceivedDescriptor TestConnCleanupAfterFDReuse TestRecvAcceptRecordSplitRead \
  TestRecvAcceptRecordEINTR TestRecvAcceptRecordClosesFdsOnError TestConn \
  TestAListenerWhoseNumberWasReusedStillClosesItsSocket; do
  grep -q "^--- PASS: $t " "$log" || { echo "$t did not pass (skipped or missing; $log)" >&2; exit 1; }
done
passed=$(grep -c '^--- PASS' "$log")
for attempt in 1 2 3; do
  attempt_log="$log.TestGetRemoteAddr-$attempt"
  if (cd "$patched" && CGO_ENABLED=1 go test -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=1 -v -run "$flaky" . ) \
      >"$attempt_log" 2>&1 && grep -q '^--- PASS: TestGetRemoteAddr ' "$attempt_log"; then
    passed=$((passed + 1)); break
  fi
  # One run per log, and -v prints the test's log lines before its "--- FAIL" line. No match is a
  # result too (reported below), not a reason for set -e to end the script silently.
  reason=$(grep -E '^ +tsnetctest\.go:[0-9]+: ' "$attempt_log" | grep -v 'listening on\|listener:' | tail -1) || true
  echo "TestGetRemoteAddr attempt $attempt failed:${reason:- (no reason printed, see $attempt_log)}" >&2
  # Only the known flake is retried; any other failure (a wrong peer address, a failed dial or
  # accept) fails at once.
  [[ "$reason" =~ conn\ [0-9]+:\ short\ read:\ 0, ]] || { tail -20 "$attempt_log" >&2; exit 1; }
  [[ $attempt -lt 3 ]] || { echo "TestGetRemoteAddr failed 3 times ($log.TestGetRemoteAddr-*)" >&2; exit 1; }
done
echo "ok libtailscale tests with the patch: $passed passed (TestGetRemoteAddr on attempt $attempt)"
