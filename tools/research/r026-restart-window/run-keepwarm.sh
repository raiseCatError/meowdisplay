#!/bin/zsh
# R-026 keep-warm strategies: resume quality against the traffic and CPU each costs while idle.
# Same harness as run 3 (window 8, DERP only, shaped link), plus wire byte counters and rusage.
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/idleexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH" TS_DEBUG_ALWAYS_USE_DERP=1 WINDOW=8
cd $E
go test -tags ts_omit_logtail -c -o $E/idle.test . || exit 1
run() { env "$@" $E/idle.test -test.run TestIdleResume -test.count=1 -test.timeout 180s 2>&1 | grep RESULT | tr '\n' ' '; echo; }
for rep in 1 2 3; do
  # 300 ms RTT (150 ms each way), 6 Mbit/s
  run VARIANT=wan-none IDLE_S=12
  run VARIANT=wan-fixed-100 IDLE_S=12 KEEPWARM_MODE=fixed KEEPWARM_MS=100
  run VARIANT=wan-rto-0.5 IDLE_S=12 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.5
  run VARIANT=wan-rto-0.8 IDLE_S=12 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.8
  run VARIANT=wan-receiver-100 IDLE_S=12 KEEPWARM_MODE=receiver KEEPWARM_MS=100
  run VARIANT=wan-rto-0.5-bound30-idle45 IDLE_S=45 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.5 KEEPWARM_FOR_S=30
  # 100 ms RTT (50 ms each way): the interval follows the RTO
  run VARIANT=mid-none IDLE_S=12 DELAY_MS=50
  run VARIANT=mid-rto-0.5 IDLE_S=12 DELAY_MS=50 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.5
  # LAN: skipped below 20 ms smoothed RTT
  run VARIANT=lan-none IDLE_S=12 DELAY_MS=2 KBPS=100000 QUEUE_KB=512
  run VARIANT=lan-rto-skip20 IDLE_S=12 DELAY_MS=2 KBPS=100000 QUEUE_KB=512 KEEPWARM_MODE=rto KEEPWARM_RTO_FACTOR=0.5 KEEPWARM_SKIP_RTT_MS=20
done
