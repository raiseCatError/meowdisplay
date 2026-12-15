#!/bin/zsh
# R-026 run 2: as run-idle.sh with a receipt window of 8 frames (Latency's max) and 3 repetitions.
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/audit-2026-12-15/dialexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH" TS_DEBUG_ALWAYS_USE_DERP=1 WINDOW=8
cd $E
go test -tags ts_omit_logtail -c -o $E/idle.test . || exit 1
run() { env "$@" $E/idle.test -test.run TestIdleResume -test.count=1 -test.timeout 120s 2>&1 | grep RESULT | tr '\n' ' '; echo; }
for rep in 1 2 3; do
  run VARIANT=control-no-idle IDLE_S=0.05
  run VARIANT=idle-12s IDLE_S=12
  run VARIANT=idle-12s-keepwarm-100ms IDLE_S=12 KEEPWARM_MS=100
done
