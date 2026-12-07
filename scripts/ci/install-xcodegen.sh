#!/usr/bin/env bash
# Installs the pinned XcodeGen (scripts/ci/xcodegen.env) and prints the path of its executable.
# Fails closed, with nothing installed, on a digest or version mismatch. In GitHub Actions it also
# puts the executable on PATH for the following steps.
#
#   scripts/ci/install-xcodegen.sh [PIN_FILE]    # the tests pass their own pin file
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
pins=${1:-"$here/xcodegen.env"}
XCODEGEN_VERSION='' XCODEGEN_URL='' XCODEGEN_SHA256=''
# shellcheck source=xcodegen.env
. "$pins"
[[ $XCODEGEN_VERSION =~ ^[0-9]+(\.[0-9]+){2}$ && $XCODEGEN_SHA256 =~ ^[0-9a-f]{64}$ && -n $XCODEGEN_URL ]] ||
  { echo "::error::$pins must set XCODEGEN_VERSION, XCODEGEN_URL and XCODEGEN_SHA256" >&2; exit 1; }

root=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
work=$(mktemp -d "$root/xcodegen.XXXXXX")
dest="$root/xcodegen-$XCODEGEN_VERSION"
curl -fsSL --retry 3 --proto '=https,file' -o "$work/xcodegen.zip" "$XCODEGEN_URL" >&2
echo "$XCODEGEN_SHA256  $work/xcodegen.zip" | shasum -a 256 -c - >&2 ||
  { echo "::error::$XCODEGEN_URL does not match the pinned SHA-256" >&2; rm -rf "$work"; exit 1; }
mkdir "$work/x"
unzip -q "$work/xcodegen.zip" -d "$work/x"
# The release archive is xcodegen/bin/xcodegen beside xcodegen/share (its setting presets).
bin="$work/x/xcodegen/bin/xcodegen"
[[ -f $bin && -x $bin ]] || { echo "::error::the archive has no xcodegen/bin/xcodegen" >&2; rm -rf "$work"; exit 1; }
version=$("$bin" --version 2>&1) || version="exit status $?: $version"
[[ $version == "Version: $XCODEGEN_VERSION" ]] ||
  { echo "::error::the archive reports '$version', not Version: $XCODEGEN_VERSION" >&2; rm -rf "$work"; exit 1; }
rm -rf "$dest"
mv "$work/x/xcodegen" "$dest"
rm -rf "$work"
echo "XcodeGen $XCODEGEN_VERSION ($XCODEGEN_SHA256)" >&2
if [[ -n ${GITHUB_PATH:-} ]]; then echo "$dest/bin" >> "$GITHUB_PATH"; fi
echo "$dest/bin/xcodegen"
