#!/bin/bash
# Lab framework build (offline, from a clone of the 0005 research build's work tree), then a smoke
# run: one DERP case and one direct case with a shaped direct path.
set -euo pipefail
R=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-net-lab-adverse
O=/Volumes/XcodeBuilds/tailscale-builds/netlab-lab
N=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/netlab
if [[ ! -d $O/.work ]]; then mkdir -p $O; cp -cR /Volumes/XcodeBuilds/tailscale-builds/research-dial-0005/.work $O/; rm -rf $O/.work/patched $O/.work/arch; fi
export GOPROXY=off DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer
time "$R/tools/net-lab/lab-framework/build-lab-framework.sh" $O
nm -gU $O/macos/MeowTailnet.framework/MeowTailnet | grep -c . || true
go_tool=$(ls -d $O/.work/go*/go | head -1)
strings $O/macos/MeowTailnet.framework/MeowTailnet | grep -c 'MEOW_LAB_UDP_' || true
export NETLAB_FRAMEWORK=$O/macos/MeowTailnet.framework/MeowTailnet NETLAB_GOROOT=$go_tool NETLAB_GOPATH=$O/.work/gopath NETLAB_WORK=$N/work
cd $R
echo "== DERP, lab framework, no lab shaping"
printf 'tailnet window balanced 15 1 3000\n' | tools/net-lab/run.sh HEAD smoke-derp 6000 30 96
echo "== direct, shaped 6 Mbit/s 30 ms each way, 1% loss"
printf 'tailnet window balanced 15 1 3000\n' | NETLAB_DIRECT=1 MEOW_LAB_UDP_0=6000:30:0:1:1:96 MEOW_LAB_UDP_1=6000:30:0:0:1:96 \
  tools/net-lab/run.sh HEAD smoke-direct 6000 30 96
