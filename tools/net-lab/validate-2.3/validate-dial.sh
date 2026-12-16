#!/bin/bash
# 2.3 validation, bounded dial (#427): the receiver's node goes away for 20 s and for 90 s, then comes back,
# while the Mac redials (1/s, at most 8 in flight). With patch 0005 (#427 framework, its Swift at 76c3c496)
# against the 2.3 candidate without it (5f12e9e4). DERP path, 20 Mbit/s, 30 ms each way. Under the lock.
set -uo pipefail
R=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-net-lab-adverse
N=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/netlab
G=/Volumes/XcodeBuilds/tailscale-builds/23-vpn-routes/.work
export NETLAB_GOROOT=$G/go1.27.4/go NETLAB_GOPATH=$G/gopath NETLAB_WORK=${NETLAB_WORK:-/Volumes/XcodeBuilds/tailscale-builds/netlab-lab/run-work}
export DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer GOPROXY=off
cd $R
for arm in "with-0005 23-fix-dial 76c3c496" "without-0005 23-vpn-routes 5f12e9e4"; do
  set -- $arm
  for outage in 20000 90000; do
    echo "== $1 outage ${outage} ms"
    printf 'tailnet window balanced 10 1 3000\n' | NETLAB_FRAMEWORK=/Volumes/XcodeBuilds/tailscale-builds/$2/macos/MeowTailnet.framework/MeowTailnet \
      NETLAB_TAILNET_REF=$3 MEOW_DIALTEST=$outage tools/net-lab/run.sh 5f12e9e4 dial-$1-$outage 20000 30 256 2>&1 | grep -E 'RESULT|FAIL|error|probe failed' || true
  done
done
