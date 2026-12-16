#!/bin/bash
# Lab framework only (offline), seeded from a clone of the 0005 research build's work tree. The smoke and
# validation runs are separate jobs.
set -euo pipefail
R=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-net-lab-adverse
O=/Volumes/XcodeBuilds/tailscale-builds/netlab-lab
if [[ ! -d $O/.work ]]; then mkdir -p $O; cp -cR /Volumes/XcodeBuilds/tailscale-builds/research-dial-0005/.work $O/; rm -rf $O/.work/patched $O/.work/arch; fi
export GOPROXY=off DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer
time "$R/tools/net-lab/lab-framework/build-lab-framework.sh" $O
strings $O/macos/MeowTailnet.framework/MeowTailnet | grep -c 'MEOW_LAB_UDP_'
