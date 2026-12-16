#!/bin/zsh
# R-026 keep-warm, round 2: idle past 45 s
# Same harness as run 3 (window 8, DERP only, shaped link), plus wire byte counters and rusage.
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/idleexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH" TS_DEBUG_ALWAYS_USE_DERP=1 WINDOW=8
cd $E
go test -tags ts_omit_logtail -c -o $E/idle.test . || exit 1
run() { env "$@" $E/idle.test -test.run TestIdleResume -test.count=1 -test.timeout 180s 2>&1 | grep RESULT | tr '\n' ' '; echo; }
# Long idle (45 s, past magicsock's 45 s session-active timeout): baseline, and unbounded keep-warm.
for rep in 1 2 3; do
  run VARIANT=wan-none-idle45 IDLE_S=45
  run VARIANT=wan-fixed-100-idle45 IDLE_S=45 KEEPWARM_MODE=fixed KEEPWARM_MS=100
  run VARIANT=mid-none-idle45 IDLE_S=45 DELAY_MS=50
  run VARIANT=mid-rto-0.5-idle45 IDLE_S=45 DELAY_MS=50 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.5
done
