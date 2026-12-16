#!/bin/bash
# Checks a built or cached MeowTailnet.xcframework before anything embeds it: that it was built from
# exactly the pins in pins.sh (BUILD-INFO.txt beside it) and that every slice is what the apps load.
# Fails on the first difference. Read-only.
#
#   scripts/tailscale/verify-framework.sh OUT_DIR     (OUT_DIR/MeowTailnet.xcframework, OUT_DIR/BUILD-INFO.txt)
#
# Per slice: the binary's SHA-256 recorded in BUILD-INFO.txt by the run that made it, the platform
# and architectures, the minimum OS, the install name, system-only
# dependencies, exports limited to the C API and including every symbol the apps resolve
# (Shared/TailnetLibrary.swift), no log upload endpoint, the bundle's Info.plist, its privacy
# manifest (equal to framework/PrivacyInfo.xcprivacy), third-party notices that cover every module
# each architecture's Go build info records, each with a license text, and a signature that verifies.
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '5,6p' "$0" >&2; exit 2; }
out=$(cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# shellcheck source=pins.sh
source "$here/pins.sh"
xcf="$out/MeowTailnet.xcframework"
info="$out/BUILD-INFO.txt"
fail() { echo "error: verify-framework: $*" >&2; exit 1; }
[[ -d "$xcf" ]] || fail "$xcf is missing"
[[ -f "$info" ]] || fail "$info is missing"

# Provenance: the recorded build inputs must be today's pins, line for line.
tags=$(IFS=,; echo "${OMIT[*]/#/ts_omit_}")
expected=("go $GO_VERSION ($GO_SHA256)" "libtailscale $LIBTAILSCALE_COMMIT" "tags $tags")
for entry in "${PATCHES[@]}"; do expected+=("patch ${entry%%=*} ${entry#*=}"); done
expected+=("overlay meow_quiet_logs.go $(shasum -a 256 "$here/overlay/meow_quiet_logs.go" | cut -d' ' -f1)")
expected+=("macos $MACOS_TARGET, ios $IOS_TARGET (the Go 1.27 linker itself requires macOS 13.0)")
for ((i = 0; i < ${#expected[@]}; i++)); do
  actual=$(sed -n "$((i + 1))p" "$info")
  [[ "$actual" == "${expected[$i]}" ]] || fail "BUILD-INFO line $((i + 1)) is '$actual', expected '${expected[$i]}'"
done
[[ "$tags" == *ts_omit_logtail* ]] || fail "the pins no longer omit logtail"
# Every patch on disk must be pinned (a patch file nobody pins would never be applied).
for file in "$here"/patches/*.patch; do
  grep -q "^patch $(basename "$file") $(shasum -a 256 "$file" | cut -d' ' -f1)\$" "$info" ||
    fail "$(basename "$file") is not in BUILD-INFO with its current checksum"
done

# Each pinned patch names a function it adds (a build can record a patch it never applied).
patch_symbols=()
for entry in "${PATCHES[@]}"; do
  symbol=""
  for marker in "${PATCH_SYMBOLS[@]}"; do [[ "${marker%%=*}" == "${entry%%=*}" ]] && symbol=${marker#*=}; done
  [[ -n "$symbol" ]] || fail "pins.sh gives no PATCH_SYMBOLS entry for ${entry%%=*}"
  patch_symbols+=("$symbol")
done
thin=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/verify-framework.XXXXXX")
trap 'rm -rf "$thin"' EXIT

# The symbols the apps resolve with dlsym, read from the loader itself so the two can't drift.
required=$(grep -oE 'symbol\("tailscale_[a-z_]+"' "$root/Shared/TailnetLibrary.swift" | sed -E 's/symbol\("(.*)"/_\1/' | sort -u)
[[ $(wc -l <<<"$required") -ge 10 ]] || fail "could not read the required symbols from Shared/TailnetLibrary.swift"

# The xcframework lists exactly the three slices.
libraries=$(plutil -extract AvailableLibraries json -o - "$xcf/Info.plist" |
  python3 -I -c 'import json,sys; print("\n".join(sorted(l["LibraryIdentifier"] for l in json.load(sys.stdin))))')
[[ "$libraries" == $'ios-arm64\nios-arm64-simulator\nmacos-arm64_x86_64' ]] || fail "unexpected slices: $libraries"

check_slice() {   # ID BINARY_RELATIVE RESOURCES_RELATIVE ARCHS PLATFORM MINOS MINKEY
  local id=$1 rel=$2 res=$3 archs=$4 platform=$5 minos=$6 minkey=$7
  local fw="$xcf/$id/MeowTailnet.framework" binary deps exports missing a build
  binary="$fw/$rel"
  [[ -f "$binary" ]] || fail "$id: no binary at $rel"
  # Bound to BUILD-INFO.txt: the run that recorded these inputs put this binary here.
  grep -qx "slice $id $(shasum -a 256 "$binary" | cut -d' ' -f1)" "$info" ||
    fail "$id: the binary is not the one BUILD-INFO.txt records (a later or partial build?)"
  [[ "$(lipo -archs "$binary")" == "$archs" ]] || fail "$id: architectures $(lipo -archs "$binary"), expected $archs"
  for a in $archs; do
    build=$(vtool -arch "$a" -show-build "$binary")
    grep -qE "platform $platform\$" <<<"$build" || fail "$id/$a: not built for $platform"
    grep -qE "minos $minos\$" <<<"$build" || fail "$id/$a: minimum OS is not $minos"
  done
  for a in $archs; do
    [[ "$(otool -arch "$a" -D "$binary" | tail -1)" == "@rpath/MeowTailnet.framework/MeowTailnet" ]] || fail "$id/$a: install name"
  done
  # Only the system: nothing else to embed, find or load.
  linked=$(otool -L "$binary") || fail "$id: otool failed"
  deps=$(grep -E '^[[:space:]]' <<<"$linked" | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' |
    grep -v '^@rpath/MeowTailnet.framework/MeowTailnet$' || true)
  [[ -z "$deps" ]] || fail "$id: non-system dependencies: $deps"
  for a in $archs; do
    exports=$(nm -arch "$a" -gU "$binary" | awk '{print $NF}' | sort -u)
    grep -qv '^_tailscale_' <<<"$exports" && fail "$id/$a exports more than the C API: $(grep -v '^_tailscale_' <<<"$exports" | head -5)"
    missing=$(comm -23 <(echo "$required") <(echo "$exports"))
    [[ -z "$missing" ]] || fail "$id/$a lacks symbols the apps resolve: $missing"
  done
  # Read per architecture: the patched functions are in each, the log uploader in none.
  for a in $archs; do
    if [[ "$archs" == *" "* ]]; then
      lipo "$binary" -thin "$a" -output "$thin/$a" || fail "$id: could not extract $a"
    else
      cp "$binary" "$thin/$a"
    fi
    strings -a "$thin/$a" >"$thin/$a.strings"   # to a file: grep -q would end the pipe early (pipefail)
    for symbol in "${patch_symbols[@]}"; do
      grep -qF "$symbol" "$thin/$a.strings" || fail "$id/$a lacks $symbol: a pinned patch is not in this build"
    done
    # ts_omit_logtail builds logtail's stub instead of its uploader (logtail.go), so none of the
    # uploader's functions is linked. (The host name alone proves nothing: net/tlsdial compares
    # against it, and only some architectures keep that string.)
    if grep -qE 'tailscale\.com/logtail\.\(\*Logger\)\.(upload|sendLocked|drainPending)' "$thin/$a.strings"; then
      fail "$id/$a: contains logtail's log uploader"
    fi
    embedded_modules "$thin/$a" >"$thin/$a.modules" || fail "$id/$a: could not read the Go build info"
  done
  [[ "$(plutil -extract CFBundleExecutable raw "$fw/$res/Info.plist")" == MeowTailnet ]] || fail "$id: CFBundleExecutable"
  [[ "$(plutil -extract "$minkey" raw "$fw/$res/Info.plist")" == "$minos" ]] || fail "$id: $minkey is not $minos"
  plutil -lint "$fw/$res/PrivacyInfo.xcprivacy" >/dev/null || fail "$id: privacy manifest does not parse"
  cmp -s "$fw/$res/PrivacyInfo.xcprivacy" "$here/framework/PrivacyInfo.xcprivacy" || fail "$id: privacy manifest differs from framework/PrivacyInfo.xcprivacy"
  check_notices "$id" "$fw/$res/NOTICES.txt" "$thin" $archs
  codesign --verify --strict "$fw" 2>/dev/null || fail "$id: the bundle's signature does not verify"
  echo "ok $id: $archs, $platform $minos, $(stat -f %z "$binary") bytes"
}

# The modules a Go binary records it was built from ("path version", one per line), parsed from its
# build info as debug/buildinfo does, without a Go toolchain: exactly one header, the inline
# (flags & 2) format, the module record between Go's sentinels. Fails on anything else, and on a
# replaced module (=>), which the notices would not describe.
embedded_modules() {   # THIN_BINARY -> stdout
  python3 -I - "$1" "$GO_VERSION" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
magic = b"\xff Go buildinf:"
if data.count(magic) != 1:
    sys.exit(f"{data.count(magic)} Go build info headers, expected 1")
at = data.find(magic)
if at % 16 or data[at + 15] & 2 == 0:
    sys.exit("Go build info is not in the inline format")
def uvarint(pos):
    value = shift = 0
    while True:
        byte = data[pos]; pos += 1
        value |= (byte & 0x7F) << shift; shift += 7
        if byte < 0x80:
            return value, pos
n, pos = uvarint(at + 32)
version = data[pos:pos + n].decode(); pos += n
if version != "go" + sys.argv[2]:
    sys.exit(f"built with {version}, expected go{sys.argv[2]}")
n, pos = uvarint(pos)
mod = data[pos:pos + n]
start = b"0w\xaf\x0c\x92t\x08\x02A\xe1\xc1\x07\xe6\xd6\x18\xe6"
end = b"\xf92C1\x86\x18 r\x00\x82B\x10A\x16\xd8\xf2"
if len(mod) < 33 or not mod.startswith(start) or not mod.endswith(b"\n" + end):
    sys.exit("the module record lacks Go's sentinels")
deps = 0
for line in mod[16:-16].decode().splitlines():
    fields = line.split("\t")
    if fields[0] == "=>":
        sys.exit(f"a replaced module: {line}")
    if fields[0] == "dep":
        if len(fields) < 3:
            sys.exit(f"a malformed module line: {line}")
        print(fields[1], fields[2]); deps += 1
if deps == 0:
    sys.exit("no modules in the Go build info")
PY
}

# Names the pins, the Go runtime, libtailscale, and only modules of this build; covers every module
# the binaries record; gives each section at least one license file and each file a text; and is
# the text BUILD-INFO.txt records, which the build job compared byte for byte with the verified
# module sources (check-notices.sh): this job has no sources to compare with.
check_notices() {   # ID FILE THIN_DIR ARCH...
  local id=$1 file=$2 thin_dir=$3 sections module a; shift 3
  [[ -s "$file" ]] || fail "$id: no NOTICES.txt"
  grep -qx "notices $id $(shasum -a 256 "$file" | cut -d' ' -f1)" "$info" ||
    fail "$id: NOTICES.txt is not the one BUILD-INFO.txt records"
  [[ "$(head -1 "$file")" == "MeowTailnet third-party notices (libtailscale $LIBTAILSCALE_COMMIT, Go $GO_VERSION)" ]] ||
    fail "$id: NOTICES.txt names other pins"
  grep -qx "==== Go (runtime and standard library) $GO_VERSION" "$file" || fail "$id: NOTICES.txt lacks Go"
  grep -qx "==== github.com/tailscale/libtailscale $LIBTAILSCALE_COMMIT" "$file" || fail "$id: NOTICES.txt lacks libtailscale"
  sections=$(grep -E '^==== ' "$file" | grep -vE '^==== (Go |github\.com/tailscale/libtailscale )' | sed 's/^==== //')
  [[ $(wc -l <<<"$sections") -ge 10 ]] || fail "$id: NOTICES.txt lists too few modules"
  while read -r module; do
    grep -qxF "$module" "$info" || fail "$id: NOTICES.txt names $module, which BUILD-INFO.txt doesn't"
  done <<<"$sections"
  for a in "$@"; do
    while read -r module; do
      grep -qxF "==== $module" "$file" || fail "$id/$a: links $module, which NOTICES.txt doesn't cover"
    done <"$thin_dir/$a.modules"
  done
  # Every section has a file and every file a text: a header followed only by blank lines is no license.
  awk 'function done_file() { if (f != "" && !t) { print f; exit 1 } }
       function done_section() { done_file(); if (h != "" && !n) { print h; exit 1 } }
       /^==== / { done_section(); h = $0; n = 0; f = ""; next }
       /^---- / { done_file(); f = $0; t = 0; n++; next }
       /[^[:space:]]/ { if (h == "") next; if (f == "") { print h ": text outside a file"; exit 1 }; t = 1 }
       END { done_section() }' "$file" >"$thin_dir/empty" ||
    fail "$id: NOTICES.txt has an empty section: $(cat "$thin_dir/empty")"
}

check_slice macos-arm64_x86_64 Versions/A/MeowTailnet Versions/A/Resources "x86_64 arm64" MACOS "$MACOS_TARGET" LSMinimumSystemVersion
check_slice ios-arm64 MeowTailnet . arm64 IOS "$IOS_TARGET" MinimumOSVersion
check_slice ios-arm64-simulator MeowTailnet . arm64 IOSSIMULATOR "$IOS_TARGET" MinimumOSVersion
echo "ok MeowTailnet.xcframework matches pins.sh ($LIBTAILSCALE_COMMIT, Go $GO_VERSION, ${#PATCHES[@]} patches)"
