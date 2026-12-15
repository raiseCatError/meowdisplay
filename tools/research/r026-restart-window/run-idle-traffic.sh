#!/bin/zsh
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/idleexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH" TS_DEBUG_ALWAYS_USE_DERP=1
cd $E
go test -tags ts_omit_logtail -c -o $E/idle.test . || exit 1
env VARIANT=derp-only IDLE_S=120 $E/idle.test -test.run TestIdleTraffic -test.count=1 -test.timeout 300s 2>&1 | grep RESULT
