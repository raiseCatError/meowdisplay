#!/bin/bash
# The release workflows' framework job (release-mac.yml, release-ios.yml): builds
# MeowTailnet.xcframework from pins.sh, runs libtailscale's tests with the carried patches,
# compares the notices with the license texts of what each slice links, verifies the result against the pins, proves the packaging checks still catch damaged builds,
# and packs it for the signing job, which checks the archive's SHA-256 and verifies it again.
# Runs without secrets: the Go toolchain and modules are downloaded here, never next to a
# signing key.
#
#   scripts/tailscale/release-framework.sh OUT_DIR ARCHIVE.tgz
set -euo pipefail
[[ $# -eq 2 ]] || { sed -n '9p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
out=$1 archive=$2
[[ ! -e "$out/MeowTailnet.xcframework" ]] || { echo "error: $out already has a framework: build into an empty directory" >&2; exit 1; }
"$here/build-libtailscale.sh" "$out" macos ios ios-sim xcframework
"$here/test-libtailscale-patches.sh" "$out"
"$here/check-notices.sh" "$out"
"$here/verify-framework.sh" "$out"
MEOW_REQUIRE_NOTICE_SOURCES=YES "$here/test-packaging-checks.sh" "$out"
tar -C "$out" -czf "$archive" MeowTailnet.xcframework BUILD-INFO.txt
echo "packed $(basename "$archive"): $(shasum -a 256 "$archive" | cut -d' ' -f1)"
