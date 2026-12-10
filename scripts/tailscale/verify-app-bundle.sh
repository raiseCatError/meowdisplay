#!/bin/bash
# Checks how a built app carries MeowTailnet.framework (integrated Tailscale, ADR-003). Read-only.
#
#   scripts/tailscale/verify-app-bundle.sh present APP OUT_DIR   the framework must be embedded, from OUT_DIR's xcframework
#   scripts/tailscale/verify-app-bundle.sh absent APP            a build without it: nothing of it in the app
#
# present: the framework sits where TailnetLibrary.bundledBinaryURL looks (Contents/Frameworks on
# macOS, Frameworks on iOS), as the bundle layout the platform needs; its binary is the verified
# slice's (code signature aside); headers and module map are gone; its privacy manifest and notices
# are there; no binary in the app links it (it is only ever loaded with dlopen); and when the app
# is signed, the whole bundle verifies, the framework carries the app's team and, on macOS, the
# hardened runtime. Prints the sizes. Run verify-framework.sh on OUT_DIR first.
#
# Release checks set MEOW_TAILNET_REQUIRE_SIGNED=YES (an unsigned app fails) and
# MEOW_TAILNET_PLATFORM=macos|iphoneos (the app must be built for that platform).
set -euo pipefail
fail() { echo "error: verify-app-bundle: $*" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
mode=${1:-}
case "$mode" in
  present) [[ $# -eq 3 ]] || { sed -n '4,5p' "$0" >&2; exit 2; } ;;
  absent) [[ $# -eq 2 ]] || { sed -n '4,5p' "$0" >&2; exit 2; } ;;
  *) sed -n '4,5p' "$0" >&2; exit 2 ;;
esac
app=$(cd "$2" && pwd)
[[ "$app" == *.app ]] || fail "$app is not an app bundle"

if [[ -d "$app/Contents" ]]; then
  platform=macos frameworks="$app/Contents/Frameworks" slice=macos-arm64_x86_64
  info="$app/Contents/Info.plist" binary_rel=Versions/A/MeowTailnet resources_rel=Versions/A/Resources
else
  platform=ios frameworks="$app/Frameworks" info="$app/Info.plist" binary_rel=MeowTailnet resources_rel=.
  case "$(plutil -extract DTPlatformName raw "$info")" in
    iphoneos) slice=ios-arm64 ;;
    iphonesimulator) slice=ios-arm64-simulator ;;
    *) fail "unknown platform in $info" ;;
  esac
fi
if [[ -n "${MEOW_TAILNET_PLATFORM:-}" ]]; then
  built=$platform; [[ $platform == ios ]] && built=$(plutil -extract DTPlatformName raw "$info")
  [[ "$built" == "$MEOW_TAILNET_PLATFORM" ]] || fail "$app is built for $built, expected $MEOW_TAILNET_PLATFORM"
fi
main="$(dirname "$info")/$([[ $platform == macos ]] && echo MacOS/)$(plutil -extract CFBundleExecutable raw "$info")"
[[ -f "$main" ]] || fail "no main executable at $main"
name=$(basename "$app")

# Every Mach-O file in the app other than the framework's own binary.
others=()
while IFS= read -r -d '' file; do
  [[ "$file" == "$frameworks/MeowTailnet.framework/"* ]] && continue
  kind=$(file -b "$file") || fail "file failed on $file"
  [[ "$kind" == *Mach-O* ]] && others+=("$file")
done < <(find "$app" -type f -perm -u+x -print0)
(( ${#others[@]} > 0 )) || fail "found no executables in $app"
for file in "${others[@]}"; do
  links=$(otool -L "$file") || fail "otool failed on ${file#"$app"/}"
  if grep -q 'MeowTailnet' <<<"$links"; then fail "${file#"$app"/} links MeowTailnet (it must only be loaded with dlopen)"; fi
done

if [[ "$mode" == absent ]]; then
  found=$(find "$app" -iname '*MeowTailnet*' | head -3)
  [[ -z "$found" ]] || fail "$name has MeowTailnet in a build without it: $found"
  echo "ok $name ($platform): no MeowTailnet, $(du -sk "$app" | cut -f1) KiB"
  exit 0
fi

out=$(cd "$3" && pwd)
fw="$frameworks/MeowTailnet.framework"
source_fw="$out/MeowTailnet.xcframework/$slice/MeowTailnet.framework"
[[ -d "$fw" ]] || fail "$name has no MeowTailnet.framework in ${frameworks#"$app"/}"
[[ -d "$source_fw" ]] || fail "$source_fw is missing"
[[ $(find "$frameworks" -maxdepth 1 -iname '*MeowTailnet*' | wc -l) -eq 1 ]] || fail "more than one MeowTailnet in ${frameworks#"$app"/}"
[[ -z "$(find "$app" -iname '*MeowTailnet*' -not -path "$fw" -not -path "$fw/*")" ]] || fail "MeowTailnet outside ${frameworks#"$app"/}"
if [[ $platform == macos ]]; then
  [[ "$(readlink "$fw/Versions/Current")" == A ]] || fail "Versions/Current is not A"
  for link in MeowTailnet Resources; do
    [[ "$(readlink "$fw/$link")" == "Versions/Current/$link" ]] || fail "$link is not a link into Versions/Current"
  done
fi
for dir in Headers Modules Versions/A/Headers Versions/A/Modules; do
  [[ ! -e "$fw/$dir" ]] || fail "the embedded framework still has $dir"
done

# The same code as the verified slice: compare with the signatures removed (the build re-signs it
# with the app's identity when it signs the app). Only __LINKEDIT's vmsize, which each signer sizes
# for its own signature, may differ (macho_code.py).
scratch=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/verify-app.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp "$fw/$binary_rel" "$scratch/embedded" && cp "$source_fw/$binary_rel" "$scratch/verified"
codesign --remove-signature "$scratch/embedded" 2>/dev/null || true
codesign --remove-signature "$scratch/verified" 2>/dev/null || true
why=$(python3 -I "$here/macho_code.py" "$scratch/embedded" "$scratch/verified" 2>&1) ||
  fail "the embedded binary is not the verified $slice slice ($why)"
for file in PrivacyInfo.xcprivacy NOTICES.txt Info.plist; do
  cmp -s "$fw/$resources_rel/$file" "$source_fw/$resources_rel/$file" || fail "the embedded $file differs from the verified slice's"
done

# Signed: the framework and the app must verify, nested code included. Unsigned (CODE_SIGNING_ALLOWED=NO):
# the framework keeps the ad-hoc signature it was built with, which must still verify.
codesign --verify --strict "$fw" 2>/dev/null || fail "the embedded framework's signature does not verify"
# A signed bundle seals its resources (a linker-signed main executable alone is not a signed app).
if [[ -f "$(dirname "$info")/_CodeSignature/CodeResources" || -f "$app/_CodeSignature/CodeResources" ]]; then
  codesign --verify --deep --strict "$app" || fail "$name does not verify"
  # Library validation in the hardened runtime loads only code signed by the app's own team.
  team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
  app_team=$(team "$app")
  if [[ -n "$app_team" && "$app_team" != "not set" ]]; then
    [[ "$(team "$fw")" == "$app_team" ]] || fail "the framework is signed by team '$(team "$fw")', the app by '$app_team'"
  fi
  # A notarized Mac app needs the hardened runtime on every Mach-O (scripts/release/verify-mac-artifact.sh).
  # embed-framework.sh asks for it; checked here too because the Developer ID export re-signs nested
  # code, so the release's export check (fastlane check_tailnet) catches a lost flag before notarizing.
  # Per architecture: codesign shows only the host's by default.
  if [[ $platform == macos ]]; then
    archs=$(lipo -archs "$fw/$binary_rel") || fail "lipo cannot read the framework's architectures"
    for arch in $archs; do
      flags=$(codesign -dvvv --architecture "$arch" "$fw" 2>&1 | sed -n 's/^CodeDirectory .*flags=0x[0-9a-f]*(\(.*\)).*/\1/p')
      [[ ",$flags," == *,runtime,* ]] || fail "the framework's $arch code is signed without the hardened runtime (${flags:-no flags})"
    done
  fi
  signed="signed ($(codesign -dv "$app" 2>&1 | sed -n 's/^Signature=//p;s/^TeamIdentifier=/team /p' | paste -sd' ' -))"
else
  [[ "${MEOW_TAILNET_REQUIRE_SIGNED:-}" != YES ]] || fail "$app is not signed"
  signed=unsigned
fi
min_key=$([[ $platform == macos ]] && echo LSMinimumSystemVersion || echo MinimumOSVersion)
echo "ok $name ($platform, $signed): MeowTailnet $(du -sk "$fw" | cut -f1) KiB of $(du -sk "$app" | cut -f1) KiB;" \
  "app minimum $(plutil -extract "$min_key" raw "$info" 2>/dev/null || echo '?'), framework minimum" \
  "$(plutil -extract "$min_key" raw "$fw/$resources_rel/Info.plist")"
