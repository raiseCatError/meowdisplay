#!/bin/zsh
set -u
E=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/idleexp
W=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export GOTOOLCHAIN=local GOENV=off GOPATH="$W/gopath" GOMODCACHE="$W/gopath/pkg/mod" GOCACHE="$W/gocache" GOPROXY=off GOFLAGS=-mod=mod
export PATH="$(ls -d $W/go*/go/bin | head -1):$PATH"
cd $E
go test -tags ts_omit_logtail -c -o $E/udp.test . || exit 1
env VARIANT=direct $E/udp.test -test.run TestUDPAcrossTailnet -test.count=1 -test.timeout 120s 2>&1 | grep -E 'RESULT|FAIL|udp_test'
env VARIANT=derp-only TS_DEBUG_ALWAYS_USE_DERP=1 $E/udp.test -test.run TestUDPAcrossTailnet -test.count=1 -test.timeout 120s 2>&1 | grep -E 'RESULT|FAIL|udp_test'
