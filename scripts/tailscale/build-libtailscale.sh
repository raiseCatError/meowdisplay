#!/bin/bash
# Builds libtailscale (tsnet as a C archive) for the embedded Tailscale option from pinned,
# checksum-verified sources. Nothing here runs at app build time, and the app never downloads
# code: this script is run on purpose (by a developer or a CI job) and its output is an input
# to the Xcode build.
#
#   scripts/tailscale/build-libtailscale.sh OUT_DIR [macos|ios|ios-sim|xcframework]...
#
# macos is universal (arm64 + x86_64: the Mac apps still support Intel). xcframework packages
# the platforms built in the same run as MeowTailnet.xcframework: a dynamic framework the apps
# embed but never link, and load with dlopen only when integrated Tailscale is turned on, so
# with the option off no Go runtime starts and nothing of tsnet runs (ADR-003).
# BUILD-INFO.txt (the build inputs, and each slice's SHA-256) is written only by a run that makes
# the xcframework.
#
# Pins (pins.sh; change them together, after reading the upstream changes):
#   - Go GO_VERSION, its official darwin-arm64 archive checked against GO_SHA256 (go.dev/dl).
#   - libtailscale LIBTAILSCALE_COMMIT; its go.sum pins every Go module, and `go mod verify`
#     checks the module cache against it (GOFLAGS=-mod=readonly: nothing is upgraded).
#
# Downstream patches (patches/, each pinned by SHA256 below) are applied to an export of the
# pinned commit; the verified checkout itself is never modified. Each names the upstream change
# that retires it.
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

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=pins.sh
source "$here/pins.sh"

if [[ $# -lt 2 ]]; then
  sed -n '2,10p' "$0" >&2
  exit 2
fi
out=$(mkdir -p "$1" && cd "$1" && pwd)
shift
[[ "$(uname -s)/$(uname -m)" == "Darwin/arm64" ]] || { echo "needs an Apple silicon Mac" >&2; exit 1; }
[[ " $* " != *" xcframework "* || "${@: -1}" == xcframework ]] || { echo "xcframework must come last" >&2; exit 2; }
# tools/net-lab/lab-framework adds lab-only files through the overlay; such a build is never packaged.
[[ -z "${MEOW_LAB_OVERLAY_ENTRIES:-}" || " $* " != *" xcframework "* ]] ||
  { echo "a net-lab build (MEOW_LAB_OVERLAY_ENTRIES) cannot make the xcframework" >&2; exit 2; }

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

# The pinned tree, exported fresh and patched. Builds run here; $src stays as verified.
patched="$work/patched"
rm -rf "$patched"
mkdir -p "$patched"
git -C "$src" archive "$LIBTAILSCALE_COMMIT" | tar -x -C "$patched"
# Each patch's marker (pins.sh PATCH_SYMBOLS) must be a function the patch adds: absent from the
# pinned source, or verify-framework.sh would find it in a build without the patch.
for marker in "${PATCH_SYMBOLS[@]}"; do
  symbol=${marker#*=}
  if [[ "$symbol" =~ ^main\.\(\*([A-Za-z_]+)\)\.([A-Za-z_]+)$ ]]; then
    pattern="^func \([A-Za-z_]+ \*${BASH_REMATCH[1]}\) ${BASH_REMATCH[2]}\("
  elif [[ "$symbol" =~ ^main\.([A-Za-z_]+)$ ]]; then
    pattern="^func ${BASH_REMATCH[1]}\("
  else
    echo "error: cannot read the marker $symbol" >&2; exit 1
  fi
  if grep -qE "$pattern" "$patched"/*.go; then
    echo "error: ${marker%%=*}'s marker $symbol is already in $LIBTAILSCALE_COMMIT" >&2; exit 1
  fi
done
patch_info=()
for entry in "${PATCHES[@]}"; do
  name=${entry%%=*} sum=${entry#*=}
  echo "$sum  $here/patches/$name" | shasum -a 256 -c - >/dev/null
  # git apply inside another repository's tree (this checkout, when OUT_DIR is in it) skips every
  # path it considers outside the current directory and still exits 0, so discovery stops at the
  # export, and each patch must then reverse-apply cleanly: applied, all of it.
  (cd "$patched" && GIT_CEILING_DIRECTORIES=$(dirname "$patched") git apply --whitespace=nowarn "$here/patches/$name")
  (cd "$patched" && GIT_CEILING_DIRECTORIES=$(dirname "$patched") git apply --check --reverse "$here/patches/$name") ||
    { echo "error: $name did not apply to $LIBTAILSCALE_COMMIT" >&2; exit 1; }
  patch_info+=("patch $name $sum")
done

# The overlay adds our files to libtailscale's package main.
overlay="$work/overlay.json"
printf '{"Replace":{"%s":"%s"%s}}\n' "$patched/meow_quiet_logs.go" "$here/overlay/meow_quiet_logs.go" \
  "${MEOW_LAB_OVERLAY_ENTRIES:+,$MEOW_LAB_OVERLAY_ENTRIES}" > "$overlay"

build() {   # NAME GOOS GOARCH SDK CLANG_TARGET -> $work/arch/NAME/libtailscale.a
  local name=$1 goos=$2 arch=$3 sdk=$4 target=$5 sdk_path clang
  sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
  clang=$(xcrun --sdk "$sdk" --find clang)
  mkdir -p "$work/arch/$name"
  (cd "$patched" && CGO_ENABLED=1 GOOS=$goos GOARCH=$arch CC="$clang" \
      CGO_CFLAGS="-isysroot $sdk_path -target $target" CGO_LDFLAGS="-isysroot $sdk_path -target $target" \
      go build -overlay "$overlay" -ldflags=-w -buildmode=c-archive -o "$work/arch/$name/libtailscale.a")
}

# PLATFORM SDK MIN_FLAG ARCH... : the static archive (interop, tests) and the dynamic framework.
package() {
  local platform=$1 sdk=$2 minflag=$3; shift 3
  local archs=("$@") archives=() a
  for a in "${archs[@]}"; do archives+=("$work/arch/$platform-$a/libtailscale.a"); done
  mkdir -p "$out/$platform"
  lipo -create "${archives[@]}" -output "$out/$platform/libtailscale.a"
  # Only the C API is exported; the Go runtime starts when the framework is loaded.
  local fw="$out/$platform/MeowTailnet.framework" sdk_path arch_flags=()
  sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
  for a in "${archs[@]}"; do arch_flags+=(-arch "$a"); done
  rm -rf "$fw"
  # macOS frameworks are versioned bundles (codesign refuses a flat one there); iOS ones are flat.
  local root="$fw" resources="$fw"
  if [[ "$platform" == macos ]]; then
    root="$fw/Versions/A" resources="$fw/Versions/A/Resources"
  fi
  mkdir -p "$root/Headers" "$root/Modules" "$resources"
  printf '_tailscale_*\n' > "$work/exports.txt"
  xcrun --sdk "$sdk" clang -dynamiclib "${arch_flags[@]}" -isysroot "$sdk_path" "$minflag" \
    -install_name @rpath/MeowTailnet.framework/MeowTailnet \
    -Wl,-all_load "$out/$platform/libtailscale.a" -Wl,-exported_symbols_list,"$work/exports.txt" \
    -framework CoreFoundation -framework Security -framework SystemConfiguration -framework IOKit -lresolv \
    -o "$root/MeowTailnet"
  # Fail closed if a slice links the real log uploader (ts_omit_logtail leaves one no-op
  # method) or exports more than the C API. Checked before stripping the local symbols.
  for a in "${archs[@]}"; do
    local leak extra
    leak=$(nm -arch "$a" "$root/MeowTailnet" | grep 'tailscale\.com/logtail\.' | grep -v 'logtail\.(\*Logger)\.Write$' || true)
    extra=$(nm -arch "$a" -gU "$root/MeowTailnet" | grep -v ' _tailscale_' || true)
    [[ -z "$leak" ]] || { echo "$platform/$a links logtail:" >&2; echo "$leak" >&2; exit 1; }
    [[ -z "$extra" ]] || { echo "$platform/$a exports more than the C API:" >&2; echo "$extra" >&2; exit 1; }
  done
  strip -x "$root/MeowTailnet"
  cp "$patched/tailscale.h" "$root/Headers/"
  printf 'framework module MeowTailnet {\n  header "tailscale.h"\n  export *\n}\n' > "$root/Modules/module.modulemap"
  cp "$here/framework/PrivacyInfo.xcprivacy" "$resources/"
  notices "$NOTICES_GOOS" "${archs[@]}" > "$resources/NOTICES.txt"
  local minkey=MinimumOSVersion bundle_platform
  case "$platform" in
    macos) minkey=LSMinimumSystemVersion bundle_platform=MacOSX ;;
    ios) bundle_platform=iPhoneOS ;;
    ios-sim) bundle_platform=iPhoneSimulator ;;
  esac
  sed -e "s/@MINKEY@/$minkey/" -e "s/@MIN@/${minflag#*=}/" -e "s/@PLATFORM@/$bundle_platform/" \
    "$here/framework/Info.plist.in" > "$resources/Info.plist"
  plutil -lint "$resources/Info.plist" >/dev/null
  if [[ "$platform" == macos ]]; then
    ln -s A "$fw/Versions/Current"
    for a in MeowTailnet Headers Modules Resources; do ln -s "Versions/Current/$a" "$fw/$a"; done
  fi
  # The bundle must be one codesign accepts: an ad-hoc signature here, replaced by the app's own
  # when it is embedded (scripts/tailscale/embed-framework.sh).
  codesign --force --sign - --timestamp=none "$fw" >/dev/null 2>&1
  codesign --verify --strict "$fw" || { echo "$platform: the framework bundle does not verify" >&2; exit 1; }
  echo "$platform: $(stat -f %z "$root/MeowTailnet") bytes ($(lipo -archs "$root/MeowTailnet"))"
}

# Third-party notices for everything linked into the framework: the Go runtime and standard
# library, libtailscale, and each module in the build graph of any of the slice's architectures.
# A section holds every license file (LICENSE*, LICENCE*, COPYING*, NOTICE*, PATENTS*) at the
# module's root and in each directory between a linked package and that root (code a module
# vendors under its own license, such as klauspost/compress's internal/snapref), each under a
# "---- path" line. A linked module without a root license, or with an empty file, stops the build.
# verify-framework.sh checks the result against the modules each built binary records in its Go
# build info; check-notices.sh rebuilds it independently from the verified module sources and
# requires it byte for byte. NOTICES.txt's SHA-256 goes into BUILD-INFO.txt.
license_files() {   # DIR -> names, sorted
  find "$1" -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'LICENCE*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \
    -o -iname 'PATENTS*' \) ! -name '*.go' -exec basename {} \; | LC_ALL=C sort
}
notice_section() {   # TITLE ROOT RELATIVE_PATH...
  local title=$1 root=$2 file; shift 2
  printf '\n==== %s\n' "$title"
  for file in "$@"; do
    grep -q '[^[:space:]]' "$root/$file" || { echo "empty license file for $title: $file" >&2; return 1; }
    printf '\n---- %s\n\n' "$file"
    cat "$root/$file"
    [[ -z "$(tail -c 1 "$root/$file")" ]] || printf '\n'
  done
}
notices() {   # GOOS ARCH... -> stdout
  local goos=$1 a path version dir; shift
  printf 'MeowTailnet third-party notices (libtailscale %s, Go %s)\n' "$LIBTAILSCALE_COMMIT" "$GO_VERSION"
  notice_section "Go (runtime and standard library) $GO_VERSION" "$(go env GOROOT)" LICENSE PATENTS
  # shellcheck disable=SC2046 # one name per line, none with spaces
  notice_section "github.com/tailscale/libtailscale $LIBTAILSCALE_COMMIT" "$src" $(license_files "$src")
  for a in "$@"; do
    [[ "$a" == x86_64 ]] && a=amd64
    (cd "$patched" && GOOS=$goos GOARCH=$a CGO_ENABLED=1 go list -overlay "$overlay" -deps \
        -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}} {{end}}{{end}}{{.Dir}}' .)
  done | awk 'NF == 4' | LC_ALL=C sort -u >"$work/notice-packages"
  # The directories that can hold a module's notices: its root, and each directory between one of its
  # linked packages and that root. MODULE VERSION ROOT DIRECTORY.
  awk '{ print $1, $2, $3, $3
         for (d = $4; substr(d, 1, length($3) + 1) == $3 "/"; sub(/\/[^\/]*$/, "", d)) print $1, $2, $3, d }' \
    "$work/notice-packages" | LC_ALL=C sort -u >"$work/notice-dirs"
  # Their license files, found by find(1) and awk rather than by a shell loop: walking hundreds of
  # packages a fork at a time corrupts the heap of the bash 3.2 macOS ships (it dies with SIGTRAP,
  # "memory corruption of free block", on the child side of fork). MODULE VERSION ROOT RELATIVE_PATH.
  cut -d' ' -f4 "$work/notice-dirs" | LC_ALL=C sort -u | tr '\n' '\0' |
    xargs -0 sh -c 'exec find "$@" -maxdepth 1 -type f \( -iname "LICENSE*" -o -iname "LICENCE*" -o -iname "COPYING*" \
      -o -iname "NOTICE*" -o -iname "PATENTS*" \) ! -name "*.go"' sh >"$work/notice-license-paths"
  awk 'NR == FNR { d = $0; sub(/\/[^\/]*$/, "", d); found[d] = found[d] SUBSEP $0; next }
       $4 in found { n = split(substr(found[$4], 2), f, SUBSEP)
                     for (i = 1; i <= n; i++) print $1, $2, $3, substr(f[i], length($3) + 2) }' \
    "$work/notice-license-paths" "$work/notice-dirs" | LC_ALL=C sort -u >"$work/notice-files"
  while read -r path version dir; do
    awk -v p="$path" -v v="$version" '$1 == p && $2 == v { print $4 }' "$work/notice-files" >"$work/notice-module"
    grep -qiE '^(LICEN[CS]E|COPYING)' "$work/notice-module" || { echo "no license file for $path $version" >&2; return 1; }
    # shellcheck disable=SC2046
    notice_section "$path $version" "$dir" $(cat "$work/notice-module")
  done < <(cut -d' ' -f1-3 "$work/notice-packages" | LC_ALL=C sort -u -k1,1 -k2,2)
}

frameworks=() made_xcframework=false
for platform in "$@"; do
  case "$platform" in
    macos)
      build macos-arm64 darwin arm64 macosx "arm64-apple-macos$MACOS_TARGET"
      build macos-x86_64 darwin amd64 macosx "x86_64-apple-macos$MACOS_TARGET"
      NOTICES_GOOS=darwin package macos macosx "-mmacosx-version-min=$MACOS_TARGET" arm64 x86_64
      frameworks+=(-framework "$out/macos/MeowTailnet.framework") ;;
    ios)
      build ios-arm64 ios arm64 iphoneos "arm64-apple-ios$IOS_TARGET"
      NOTICES_GOOS=ios package ios iphoneos "-miphoneos-version-min=$IOS_TARGET" arm64
      frameworks+=(-framework "$out/ios/MeowTailnet.framework") ;;
    ios-sim)
      build ios-sim-arm64 ios arm64 iphonesimulator "arm64-apple-ios$IOS_TARGET-simulator"
      NOTICES_GOOS=ios package ios-sim iphonesimulator "-mios-simulator-version-min=$IOS_TARGET" arm64
      frameworks+=(-framework "$out/ios-sim/MeowTailnet.framework") ;;
    xcframework)
      rm -rf "$out/MeowTailnet.xcframework"
      xcodebuild -create-xcframework "${frameworks[@]}" -output "$out/MeowTailnet.xcframework" >/dev/null
      made_xcframework=true
      echo "xcframework: $out/MeowTailnet.xcframework" ;;
    *) echo "unknown platform $platform" >&2; exit 2 ;;
  esac
done

cp "$patched/tailscale.h" "$out/tailscale.h"
# BUILD-INFO.txt describes MeowTailnet.xcframework, so only a run that made it writes it. A
# platform-only run leaves both as they were. The slice lines bind it to the binaries this run
# put in the XCFramework; verify-framework.sh checks each.
if ! $made_xcframework; then
  echo "no xcframework in this run: BUILD-INFO.txt and MeowTailnet.xcframework left as they were" >&2
  echo "built into $out"
  exit 0
fi
{
  echo "go $GO_VERSION ($GO_SHA256)"
  echo "libtailscale $LIBTAILSCALE_COMMIT"
  echo "tags $tags"
  printf '%s\n' "${patch_info[@]}"
  echo "overlay meow_quiet_logs.go $(shasum -a 256 "$here/overlay/meow_quiet_logs.go" | cut -d' ' -f1)"
  echo "macos $MACOS_TARGET, ios $IOS_TARGET (the Go 1.27 linker itself requires macOS 13.0)"
  (cd "$patched" && go list -m all)
  for slice in macos-arm64_x86_64/MeowTailnet.framework/Versions/A/MeowTailnet \
    ios-arm64/MeowTailnet.framework/MeowTailnet ios-arm64-simulator/MeowTailnet.framework/MeowTailnet; do
    [[ ! -f "$out/MeowTailnet.xcframework/$slice" ]] ||
      echo "slice ${slice%%/*} $(shasum -a 256 "$out/MeowTailnet.xcframework/$slice" | cut -d' ' -f1)"
  done
  # Each slice's notices, bound the same way: check-notices.sh compares this text with the module
  # sources where they are, and verify-framework.sh holds every later copy to it.
  for notices in macos-arm64_x86_64/MeowTailnet.framework/Versions/A/Resources/NOTICES.txt \
    ios-arm64/MeowTailnet.framework/NOTICES.txt ios-arm64-simulator/MeowTailnet.framework/NOTICES.txt; do
    [[ ! -f "$out/MeowTailnet.xcframework/$notices" ]] ||
      echo "notices ${notices%%/*} $(shasum -a 256 "$out/MeowTailnet.xcframework/$notices" | cut -d' ' -f1)"
  done
} > "$out/BUILD-INFO.txt"
echo "built into $out"
