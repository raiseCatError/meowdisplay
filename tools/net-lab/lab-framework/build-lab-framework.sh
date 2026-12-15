#!/bin/bash
# net-lab only: a macOS MeowTailnet.framework whose magicsock can shape its direct UDP path (loss,
# delay, jitter, rate, asymmetry; see meowlab_link.go). NEVER for an app build: it is built for macOS
# alone, build-libtailscale.sh refuses to package it as an xcframework, and the shaping is off unless
# MEOW_LAB_UDP_<n> is set in the process that loads it.
#
#   tools/net-lab/lab-framework/build-lab-framework.sh OUT_DIR
#
# OUT_DIR/.work must already hold a build-libtailscale.sh work tree (Go, the verified libtailscale
# checkout and its module cache): run this offline (GOPROXY=off) against a copy of one, e.g.
# `cp -cR <release build>/.work OUT_DIR/`. The module cache itself is never edited: the hooks reach
# the build through Go's -overlay, like the existing overlay/ file.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
out=$(cd "$1" && pwd)
work="$out/.work"
[[ -d "$work/libtailscale/.git" && -d "$work/gopath/pkg/mod" ]] || { echo "seed $work first (see the header)" >&2; exit 1; }
version=$(awk '$1 == "tailscale.com" { print $2; exit }' "$work/libtailscale/go.mod")
[[ "$version" == v1.106.3 ]] || { echo "apply-hooks.py was written for tailscale.com v1.106.3, the pin has $version" >&2; exit 1; }
mod="$work/gopath/pkg/mod/tailscale.com@$version/wgengine/magicsock"
lab="$work/lab"; mkdir -p "$lab"
python3 -I "$here/apply-hooks.py" "$mod/magicsock.go" "$lab/magicsock.go"
MEOW_LAB_OVERLAY_ENTRIES="\"$mod/magicsock.go\":\"$lab/magicsock.go\",\"$mod/meowlab_link.go\":\"$here/meowlab_link.go\"" \
  "$repo/scripts/tailscale/build-libtailscale.sh" "$out" macos
echo "lab framework: $out/macos/MeowTailnet.framework (direct-path shaping: MEOW_LAB_UDP_0, MEOW_LAB_UDP_1)"
