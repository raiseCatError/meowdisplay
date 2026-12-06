#!/bin/bash
# Builds libtailscale (tsnet as a C archive) for the embedded Tailscale option from pinned,
# checksum-verified sources. Nothing here runs at app build time, and the app never downloads
# code: this script is run on purpose (by a developer or a CI job) and its output is an input
# to the Xcode build.
#
#   scripts/tailscale/build-libtailscale.sh OUT_DIR [macos|ios|ios-sim]...
#
# Pins (change them together, after reading the upstream changes):
#   - Go GO_VERSION, its official darwin-arm64 archive checked against GO_SHA256 (go.dev/dl).
#   - libtailscale LIBTAILSCALE_COMMIT; its go.sum pins every Go module, and `go mod verify`
#     checks the module cache against it (GOFLAGS=-mod=readonly: nothing is upgraded).
#
# Built without features MeowDisplay never uses (OMIT below). `ts_omit_logtail` matters for
# privacy, not size: without it a tsnet node uploads its logs to log.tailscale.com. One file is
# added through a build overlay (overlay/, the checkout stays clean): it silences Go's standard
# logger, which tsnet uses to print the login URL.
#
# Measured on 2026-12-06 (Apple silicon, Xcode 27.1), .engineering/2.3/TAILSCALE.md:
# a stripped arm64 binary that links it is about 18.4 MB on macOS and 17.6 MB on iOS (20.8 MB on
# macOS without the omissions); an idle node uses about 17 MB of memory; all three platforms
# build in under 2.5 minutes from an empty module cache.
set -euo pipefail

GO_VERSION=1.27.4
GO_SHA256=91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4
LIBTAILSCALE_REPO=https://github.com/tailscale/libtailscale.git
LIBTAILSCALE_COMMIT=da5e102031f151a30e3534766ac23a903cc6f79d
# The oldest systems the apps support (project.yml): the Mac sender and the iOS receiver.
MACOS_TARGET=14.0
IOS_TARGET=16.4
OMIT=(
  logtail                     # no log upload to Tailscale (privacy)
  ssh taildrop drive webclient serve aws kube tap capture c2n clientupdate systray tpm synology
  bird appconnectors advertiseexitnode advertiseroutes relayserver portlist netlog posture
  qrcodes completion completion_scripts doctor dbus networkmanager resolved iptables sdnotify
  syslog desktop_sessions flashappliance cloud identityfederation oauthkey acme androidbin
  androiddns linuxdnsfight osrouter tundevstats gro debugportmapper webbrowser wakeonlan
)

if [[ $# -lt 2 ]]; then
  sed -n '2,10p' "$0" >&2
  exit 2
fi
out=$(mkdir -p "$1" && cd "$1" && pwd)
shift
[[ "$(uname -s)/$(uname -m)" == "Darwin/arm64" ]] || { echo "needs an Apple silicon Mac" >&2; exit 1; }

work="$out/.work"
mkdir -p "$work"
export GOTOOLCHAIN=local GOENV=off GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod" GOCACHE="$work/gocache"
tags=$(IFS=,; echo "${OMIT[*]/#/ts_omit_}")
export GOFLAGS="-mod=readonly -trimpath -tags=$tags"

# Go, verified before it is unpacked.
goroot="$work/go$GO_VERSION"
if [[ ! -x "$goroot/go/bin/go" ]]; then
  archive="$work/go$GO_VERSION.darwin-arm64.tar.gz"
  curl -fsSL "https://go.dev/dl/go$GO_VERSION.darwin-arm64.tar.gz" -o "$archive"
  echo "$GO_SHA256  $archive" | shasum -a 256 -c -
  mkdir -p "$goroot"
  tar -xzf "$archive" -C "$goroot"
fi
export PATH="$goroot/go/bin:$PATH"
[[ "$(go env GOVERSION)" == "go$GO_VERSION" ]]

# libtailscale at the pinned commit. Only a fresh clone is moved to the pin; an existing checkout
# at another commit, or with local changes, is refused before anything touches it.
src="$work/libtailscale"
if [[ ! -d "$src/.git" ]]; then
  git clone --quiet --no-checkout "$LIBTAILSCALE_REPO" "$src"
  git -C "$src" fetch --quiet origin "$LIBTAILSCALE_COMMIT"
  git -C "$src" -c advice.detachedHead=false checkout --quiet "$LIBTAILSCALE_COMMIT"
fi
[[ "$(git -C "$src" rev-parse HEAD)" == "$LIBTAILSCALE_COMMIT" ]] ||
  { echo "$src is not at $LIBTAILSCALE_COMMIT; remove it to rebuild from the pin" >&2; exit 1; }
[[ -z "$(git -C "$src" status --porcelain --ignored)" ]] || { echo "$src has local changes" >&2; exit 1; }
(cd "$src" && go mod download && go mod verify)

# The overlay adds our files to libtailscale's package main without touching the checkout.
here=$(cd "$(dirname "$0")" && pwd)
overlay="$work/overlay.json"
printf '{"Replace":{"%s":"%s"}}\n' "$src/meow_quiet_logs.go" "$here/overlay/meow_quiet_logs.go" > "$overlay"

build() {   # PLATFORM GOOS SDK CLANG_TARGET
  local platform=$1 goos=$2 sdk=$3 target=$4 sdk_path clang
  sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
  clang=$(xcrun --sdk "$sdk" --find clang)
  mkdir -p "$out/$platform"
  (cd "$src" && CGO_ENABLED=1 GOOS=$goos GOARCH=arm64 CC="$clang" \
      CGO_CFLAGS="-isysroot $sdk_path -target $target" CGO_LDFLAGS="-isysroot $sdk_path -target $target" \
      go build -overlay "$overlay" -ldflags=-w -buildmode=c-archive -o "$out/$platform/libtailscale.a")
  echo "$platform: $(stat -f %z "$out/$platform/libtailscale.a") bytes"
}

for platform in "$@"; do
  case "$platform" in
    macos)   build macos darwin macosx "arm64-apple-macos$MACOS_TARGET" ;;
    ios)     build ios ios iphoneos "arm64-apple-ios$IOS_TARGET" ;;
    ios-sim) build ios-sim ios iphonesimulator "arm64-apple-ios$IOS_TARGET-simulator" ;;
    *) echo "unknown platform $platform" >&2; exit 2 ;;
  esac
done

cp "$src/tailscale.h" "$out/tailscale.h"
{
  echo "go $GO_VERSION ($GO_SHA256)"
  echo "libtailscale $LIBTAILSCALE_COMMIT"
  echo "tags $tags"
  echo "overlay meow_quiet_logs.go $(shasum -a 256 "$here/overlay/meow_quiet_logs.go" | cut -d' ' -f1)"
  (cd "$src" && go list -m all)
} > "$out/BUILD-INFO.txt"
echo "built into $out"
