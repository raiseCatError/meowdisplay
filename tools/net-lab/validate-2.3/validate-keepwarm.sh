#!/bin/bash
# 2.3 validation, Keep Remote Connections Ready (#431, policy from a2ddfefb): first frame after 12 s idle,
# keep-warm off and on, 3 runs each, on (a) the DERP path, 150 ms each way, with 0-50 ms stalls every 250 ms,
# with the #427 framework, and (b) the direct path, 75 ms each way, 0-20 ms jitter, 1 % loss in bursts of 3. Lab framework. Under the lock.
set -uo pipefail
R=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-net-lab-adverse
N=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/netlab
O=/Volumes/XcodeBuilds/tailscale-builds/netlab-lab
export NETLAB_FRAMEWORK=$O/macos/MeowTailnet.framework/MeowTailnet NETLAB_GOROOT=$(ls -d $O/.work/go*/go | head -1)
export NETLAB_GOPATH=$O/.work/gopath NETLAB_WORK=${NETLAB_WORK:-/Volumes/XcodeBuilds/tailscale-builds/netlab-lab/run-work} NETLAB_KEEPWARM_REF=a2ddfefb MEOW_STEPS=10:idle12000
export DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer GOPROXY=off
cd $R
cases=$'tailnet window balanced 30 1 3000\ntailnet window balanced 30 1 3000\ntailnet window balanced 30 1 3000\n'
for kw in 0 1; do
  echo "== derp jitter keepwarm=$kw"
  F=/Volumes/XcodeBuilds/tailscale-builds/23-fix-dial
  printf '%s' "$cases" | MEOW_KEEPWARM=$kw MEOW_SHAPE_JITTER=250:0:50 NETLAB_FRAMEWORK=$F/macos/MeowTailnet.framework/MeowTailnet \
    NETLAB_GOROOT=$F/.work/go1.27.4/go NETLAB_GOPATH=$F/.work/gopath NETLAB_TAILNET_REF=76c3c496 tools/net-lab/run.sh 5f12e9e4 kw-derp-$kw 6000 150 256 2>&1 | grep -E '^tailnet|FAIL|error|probe failed|meowlab' || true
  echo "== direct loss jitter keepwarm=$kw"
  printf '%s' "$cases" | MEOW_KEEPWARM=$kw NETLAB_DIRECT=1 MEOW_LAB_UDP_0=6000:75:20:1:3:256 MEOW_LAB_UDP_1=6000:75:20:1:3:256 \
    tools/net-lab/run.sh 5f12e9e4 kw-direct-$kw 6000 75 256 2>&1 | grep -E '^tailnet|FAIL|error|probe failed|meowlab' || true
done
