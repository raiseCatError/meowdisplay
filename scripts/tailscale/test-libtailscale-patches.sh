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
# teardown keeps its Go-side socket open (R-008). Measured 2026-12-06. Without 0003 (R-009), an
# accepted connection reads EOF while other Unix sockets close (about 0.5 % of accepts: Darwin's
# unp_gc flushes a descriptor held only by the message in transit), a sent connection is not held
# until C has it, and the listener socket can be closed while its other user still reads it, then
# sent to after its number was reused. The 0003 reworks after review (2026-12-07) add a test for
# each failure path: a send blocked on a full queue is woken by shutdown, a partial record shuts
# the listener down, an empty non-blocking accept (EAGAIN) leaves it up, a record whose descriptor
# was dropped still releases our copy by its sequence number, teardown keeps in-flight copies
# until a receive under way ends (also through a real TsnetAccept), closing the server shuts its
# listeners down, publishes no new one and starts nothing, waits for a start under way, starts
# nothing after a rejected first listen and cancels a waiting TsnetUp, two accepts at once each
# read a whole record, no accept reads after a damaged record, and accepts failing at once on one
# server record their errors without a data race. Each of sixteen mutations of the patched source
# makes its own test print "--- FAIL" (a timeout does not count): a lock held across the send, a
# partial record not terminal, every accept error terminal, a lost descriptor's copy not released,
# a drain during a receive, TsnetClose leaving listeners up, the sender closing its copy at once,
# unserialized reads, a damaged stream read again, an accept not registered, a listener published
# after its server closed (two ways), a start after close, a close that does not wait for a start,
# an Up close does not cancel, and an unguarded lastErr (under -race).
# Without 0004, a server leaves netns on: its listeners and dialers keep the hook that pins each
# socket to the physical default interface (another VPN's tunnel is bypassed, R-029).
# Without 0005, a dial to a peer that is listed but gone waits about 127 s, not its bound, and the
# bound's test cannot compile (it sets dialTimeout).
#
# Upstream's end-to-end TestGetRemoteAddr (three tsnet nodes, 200 connections each run) failed
# with "conn N: short read: 0" from that unp_gc flush (R-009): 5 of 100 runs unpatched, 12 of 100
# with 0001 and 0002, 0 of 100 with 0003 too (round-robin, 2026-12-06), and 0 of 100 with each of
# the four reworks of 0003 (2026-12-07). It runs 10 times here, with no retry: any failure fails the
# step.
#
# Then the whole package runs once more under the race detector (TestGetRemoteAddr included); a
# data race fails the step.
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '2,8p' "$0" >&2; exit 2; }
out=$(cd "$1" && pwd)
work="$out/.work"
patched="$work/patched"
here=$(cd "$(dirname "$0")" && pwd)
[[ -f "$patched/tailscale.go" ]] || { echo "build into $out first" >&2; exit 1; }
for p in 0001-fd-ownership.patch 0002-listener-cleanup.patch 0003-accept-in-flight.patch 0004-follow-system-routes.patch \
  0005-bounded-dial.patch; do
  grep -q "^patch $p " "$out/BUILD-INFO.txt" || { echo "$out was built without $p" >&2; exit 1; }
done

export GOTOOLCHAIN=local GOENV=off GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" \
  GOCACHE="$work/gocache" GOPROXY=off GOFLAGS=-mod=readonly
export PATH="$(ls -d "$work"/go*/go/bin | head -1):$PATH"
overlay="$work/test-overlay.json"
printf '{"Replace":{"%s":"%s","%s":"%s","%s":"%s","%s":"%s","%s":"%s","%s":"%s","%s":"%s","%s":"%s","%s":"%s"}}\n' \
  "$patched/meow_fdtest_hooks.go" "$here/patches/test/meow_fdtest_hooks.go" \
  "$patched/meow_fd_ownership_test.go" "$here/patches/test/meow_fd_ownership_test.go" \
  "$patched/meow_inflight_test.go" "$here/patches/test/meow_inflight_test.go" \
  "$patched/meow_netns_test.go" "$here/patches/test/meow_netns_test.go" \
  "$patched/meow_dialtest_hooks.go" "$here/patches/test/meow_dialtest_hooks.go" \
  "$patched/meow_dial_test.go" "$here/patches/test/meow_dial_test.go" \
  "$patched/meow_dialenv_test.go" "$here/patches/test/meow_dialenv_test.go" \
  "$patched/meow_dial_lifecycle_test.go" "$here/patches/test/meow_dial_lifecycle_test.go" \
  "$patched/meow_dial_concurrent_test.go" "$here/patches/test/meow_dial_concurrent_test.go" > "$overlay"
# The regression tests must run, not skip: -v output is checked for each by name.
log="$work/patch-tests.log"
remote_test='^TestGetRemoteAddr$'
(cd "$patched" && CGO_ENABLED=1 go test -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=1 -v -skip "$remote_test" . ) >"$log" 2>&1 ||
  { # Test failures (t.Fatal from any .go file, tsnetctest's included) and compiler errors.
    grep -E '^(--- FAIL|FAIL)|^ +[A-Za-z0-9_]+\.go:[0-9]+: |\.go:[0-9]+:[0-9]+: ' "$log" | head -40 >&2
    grep -q '\[build failed\]' "$log" && tail -40 "$log" >&2
    echo "libtailscale tests failed ($log)" >&2; exit 1; }
for t in TestReusedDescriptorNumberStillCleansUpTheEarlierConnection TestSplitRecordIsAcceptedWithItsDescriptor \
  TestTruncatedRecordClosesTheReceivedDescriptor TestConnCleanupAfterFDReuse TestRecvAcceptRecordSplitRead \
  TestRecvAcceptRecordEINTR TestRecvAcceptRecordClosesFdsOnError TestConn \
  TestAListenerWhoseNumberWasReusedStillClosesItsSocket TestASentConnectionIsHeldUntilCHasIt \
  TestAcceptedConnectionsSurviveConcurrentUnixSocketCloses TestTheListenerSocketIsNeverUsedAfterItsNumberCanBeReused \
  TestASendBlockedOnAFullQueueIsWokenByShutdown TestAPartialRecordShutsTheListenerDown \
  TestAnEmptyNonBlockingAcceptLeavesTheListenerUp TestARecordWithoutItsDescriptorReleasesOurCopy \
  TestTeardownKeepsInFlightCopiesUntilAReceiveUnderWayEnds TestClosingTheServerShutsItsListenersDown \
  TestConcurrentAcceptsEachReadAWholeRecord TestNoAcceptReadsAfterADamagedRecord \
  TestTeardownDuringARealAcceptKeepsItsConnectionLive TestAListenerIsNotPublishedAfterItsServerClosed \
  TestAClosedServerStartsNothing TestConcurrentFailedAcceptsOnOneServer \
  TestClosingAfterARejectedListenStartsNothing TestCloseWaitsForAStartUnderWay \
  TestANewServerLeavesItsSocketsToTheSystemRoutes TestADialEndsAtItsDeadlineAndAConnectionOutlivesIt \
  TestClosingTheNodeEndsAPendingDial TestAPeerThatComesBackWhileADialWaitsIsReached \
  TestConcurrentDialsToAGonePeerEachEndAtTheBoundAndReleaseEverything; do
  grep -q "^--- PASS: $t " "$log" || { echo "$t did not pass (skipped or missing; $log)" >&2; exit 1; }
done
passed=$(grep -c '^--- PASS' "$log")
remote_log="$log.TestGetRemoteAddr"
if ! (cd "$patched" && CGO_ENABLED=1 go test -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=10 -v -run "$remote_test" . ) \
    >"$remote_log" 2>&1; then
  grep -E '^ +tsnetctest\.go:[0-9]+: ' "$remote_log" | grep -v 'listening on\|listener:' | tail -5 >&2 || true
  echo "TestGetRemoteAddr failed ($remote_log)" >&2; exit 1
fi
runs=$(grep -c '^--- PASS: TestGetRemoteAddr ' "$remote_log" || true)
[[ $runs -eq 10 ]] || { echo "TestGetRemoteAddr passed $runs of 10 runs ($remote_log)" >&2; exit 1; }
race_log="$log.race"
if ! (cd "$patched" && CGO_ENABLED=1 go test -race -overlay "$overlay" -tags meow_fdtest,ts_omit_logtail -count=1 -v . ) \
    >"$race_log" 2>&1; then
  grep -E -A12 '^WARNING: DATA RACE' "$race_log" | head -40 >&2 || true
  grep -E '^(--- FAIL|FAIL)' "$race_log" | head -20 >&2 || true
  echo "libtailscale tests failed under the race detector ($race_log)" >&2; exit 1
fi
! grep -q 'WARNING: DATA RACE' "$race_log" || { echo "data race reported ($race_log)" >&2; exit 1; }
echo "ok libtailscale tests with the patches: $passed passed, TestGetRemoteAddr 10 of 10, race detector clean"
