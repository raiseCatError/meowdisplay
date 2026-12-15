#!/bin/bash
# Adverse-network matrix over the real Built-In Tailscale path (net-lab), Balanced vs Latency,
# 2.3's delivery window (HEAD = 5f12e9e4 + lab tooling). Needs build-and-smoke.sh's lab framework.
set -uo pipefail
R=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-net-lab-adverse
O=/Volumes/XcodeBuilds/tailscale-builds/netlab-lab
N=/Volumes/T7Tmp/ai-dev/scratch/23-mission/perf-research/netlab
export GOPROXY=off DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer NETLAB_ARMED=1
export NETLAB_FRAMEWORK=$O/macos/MeowTailnet.framework/MeowTailnet NETLAB_GOROOT=$(ls -d $O/.work/go*/go | head -1)
export NETLAB_GOPATH=$O/.work/gopath NETLAB_WORK=$N/work
cd $R
both() { printf 'tailnet window latency %s 1 %s\ntailnet window balanced %s 1 %s\n' "$1" "$2" "$1" "$2"; }
lab() { local label=$1 kbps=$2 delay=$3 queue=$4; shift 4; echo "=== $label"; tools/net-lab/run.sh HEAD "$label" "$kbps" "$delay" "$queue"; }
which=${1:-all}
if [[ $which == all || $which == sweep ]]; then
  # Bandwidth sweep, DERP, 30 ms each way: offered 25 % above the link (capped at 12 Mbit/s).
  for k in 1000 2000 4000 6000 10000 20000; do
    o=$(( k * 5 / 4 )); (( o > 12000 )) && o=12000
    both 20 $o | lab sweep-$k $k 30 96
  done
fi
if [[ $which == all || $which == derp ]]; then
  both 20 3000 | lab rtt300 6000 150 96
  both 20 3000 | lab rtt600 4000 300 128
  both 20 3000 | MEOW_SHAPE_JITTER=200:20:80 lab jitter-derp 6000 30 96
  both 30 3000 | MEOW_STEPS=8:1500,18:10000 lab step-down-up 10000 30 96
  both 30 3000 | MEOW_STEPS=6:pause700,12:pause700,18:pause700,24:pause700 lab outages-700ms 6000 30 96
  both 36 3000 | MEOW_STEPS=6:idle15000,21:offer8000 lab idle-then-motion 10000 75 96
fi
d() { local label=$1 mac=$2 rx=$3; shift 3; NETLAB_DIRECT=1 MEOW_LAB_SEED=7 MEOW_LAB_UDP_0=$mac MEOW_LAB_UDP_1=$rx "$@"; }
if [[ $which == all || $which == direct ]]; then
  # The direct UDP path, shaped by the lab framework (DERP shaped the same, as the fallback).
  both 20 3000 | d direct-clean 6000:30:0:0:1:96 6000:30:0:0:1:96 lab direct-clean 6000 30 96
  both 20 3000 | d direct-loss1 6000:30:0:1:1:96 6000:30:0:1:1:96 lab direct-loss1 6000 30 96
  both 20 3000 | d direct-loss3 6000:30:0:3:1:96 6000:30:0:3:1:96 lab direct-loss3 6000 30 96
  both 20 3000 | d direct-burst2x8 6000:30:0:2:8:96 6000:30:0:2:8:96 lab direct-burst2x8 6000 30 96
  both 20 3000 | d direct-jitter40 6000:30:40:0:1:96 6000:30:40:0:1:96 lab direct-jitter40 6000 30 96
  both 20 3000 | d direct-asym-up150 6000:150:0:0:1:96 6000:5:0:0:1:96 lab direct-asym-up150 6000 30 96
  both 20 3000 | d direct-asym-down150 6000:5:0:0:1:96 6000:150:0:0:1:96 lab direct-asym-down150 6000 30 96
  both 30 3000 | MEOW_STEPS=6:pause700,12:pause700,18:pause700,24:pause700 d direct-outages 6000:30:0:0:1:96 6000:30:0:0:1:96 lab direct-outages 6000 30 96
fi
if [[ $which == all || $which == isolation ]]; then
  # Two streams on one Mac node (two displays to two panes or receivers): is one slow receiver
  # felt by the other, and do two over-offered streams share a link fairly?
  two() { printf 'tailnet window latency %s 2 %s\ntailnet window balanced %s 2 %s\n' "$1" "$2" "$1" "$2"; }
  two 20 1500 | lab iso-both-fine 6000 30 96
  two 20 1500 | MEOW_SLOW_RX=1:400 lab iso-rx1-slow 6000 30 96
  two 20 3000 | lab fair-2x3000-on-4000 4000 30 96
  two 20 1500 | MEOW_SLOW_RX=1:400 d iso-direct-rx1-slow 6000:30:0:0:1:96 6000:30:0:0:1:96 lab iso-direct-rx1-slow 6000 30 96
fi
