#!/bin/zsh
# R-026 run 3: is gVisor's restart window (cwnd reset after idle > RTO) the cause, and what do
# sparser keep-warm intervals buy? Same harness as run 2 (window 8, DERP only, 6 Mbit/s, 150 ms each way).
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/idleexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH" TS_DEBUG_ALWAYS_USE_DERP=1 WINDOW=8
cd $E
go test -tags ts_omit_logtail -c -o $E/idle.test . || exit 1
run() { env "$@" $E/idle.test -test.run TestIdleResume -test.count=1 -test.timeout 120s 2>&1 | grep RESULT | tr '\n' ' '; echo; }
for rep in 1 2 3; do
  run VARIANT=idle-12s IDLE_S=12
  run VARIANT=idle-12s-no-restart IDLE_S=12 MEOW_NO_CWND_RESTART=1
  run VARIANT=idle-12s-keepwarm-100ms IDLE_S=12 KEEPWARM_MS=100
  run VARIANT=idle-12s-keepwarm-250ms IDLE_S=12 KEEPWARM_MS=250
  run VARIANT=idle-12s-keepwarm-1000ms IDLE_S=12 KEEPWARM_MS=1000
  run VARIANT=lan-idle-12s IDLE_S=12 DELAY_MS=2 KBPS=100000 QUEUE_KB=512
  run VARIANT=lan-idle-12s-no-restart IDLE_S=12 DELAY_MS=2 KBPS=100000 QUEUE_KB=512 MEOW_NO_CWND_RESTART=1
done
