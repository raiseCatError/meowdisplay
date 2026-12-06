#!/bin/bash
# Checks MeowTailnet in a Mac app as it ships: the app inside the final DMG, mounted read-only
# (scripts/release/verify-mac-artifact.sh runs this; review R-009 High 2). Read-only.
#
#   MEOW_TAILNET_REFERENCE=DIR scripts/tailscale/verify-shipped-app.sh APP
#
# With MEOW_TAILNET_REFERENCE (a verified build kept outside any build directory: the release takes
# it from tailnet-framework's archive by SHA-256), the reference must pass verify-framework.sh and
# the app's framework must be its macOS slice, code signature aside: present once, in
# Contents/Frameworks as a versioned bundle, no headers, loaded only with dlopen, the same privacy
# manifest and notices, signed with the hardened runtime by the app's team, and the whole app
# must verify (verify-app-bundle.sh present, signed mode). Without it, an app that carries
# MeowTailnet fails, unless MEOW_TAILNET_CHECKED_BY_DIGEST=1: the caller proved this DMG is
# byte-identical to one checked with the reference (release-publish.yml). An app without
# MeowTailnet passes when no reference is given.
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '5p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
app=$1
[[ -d "$app/Contents" ]] || { echo "error: verify-shipped-app: $app is not a Mac app" >&2; exit 1; }
found=$(find "$app" -iname '*MeowTailnet*' -print -quit)
if [[ -n "${MEOW_TAILNET_REFERENCE:-}" ]]; then
  "$here/verify-framework.sh" "$MEOW_TAILNET_REFERENCE" >/dev/null ||
    { echo "error: verify-shipped-app: the reference $MEOW_TAILNET_REFERENCE does not verify" >&2; exit 1; }
  result=$(MEOW_TAILNET_REQUIRE_SIGNED=YES MEOW_TAILNET_PLATFORM=macos \
    "$here/verify-app-bundle.sh" present "$app" "$MEOW_TAILNET_REFERENCE")
  fw="$app/Contents/Frameworks/MeowTailnet.framework"
  flags=$(codesign -dvvv "$fw" 2>&1 | sed -n 's/^CodeDirectory .*flags=0x[0-9a-f]*(\(.*\)).*/\1/p')
  [[ ",$flags," == *,runtime,* ]] || { echo "error: verify-shipped-app: MeowTailnet is signed without the hardened runtime ($flags)" >&2; exit 1; }
  echo "ok MeowTailnet is the verified build: ${result#ok }"
elif [[ -n "$found" ]]; then
  [[ "${MEOW_TAILNET_CHECKED_BY_DIGEST:-}" == 1 ]] ||
    { echo "error: verify-shipped-app: the app carries ${found#"$app"/}, and no verified build was given to compare it with (MEOW_TAILNET_REFERENCE)" >&2; exit 1; }
  echo "ok MeowTailnet: this DMG is byte-identical to one checked against the verified build"
else
  echo "ok no MeowTailnet in $(basename "$app")"
fi
