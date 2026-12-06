#!/bin/bash
# Proves the packaging checks catch what they are for: each case damages a copy of a verified build
# (or of an app that embeds it) and expects verify-framework.sh, verify-app-bundle.sh or
# embed-framework.sh to fail. Also checks that an intact copy passes, so a check that fails on
# everything can't look like one that works.
#
#   scripts/tailscale/test-packaging-checks.sh OUT_DIR    (a build verify-framework.sh accepts)
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '7p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
out=$(cd "$1" && pwd)
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/packaging-checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
passed=0
caught() {   # NAME COMMAND...: the command must fail
  local name=$1; shift
  local reason
  if reason=$("$@" 2>&1 >/dev/null); then echo "error: not caught: $name" >&2; exit 1; fi
  passed=$((passed + 1)); echo "caught: $name: $(grep -m1 'error' <<<"$reason" | cut -c1-140)"
}
fresh() {   # a copy of the build in $work/b
  rm -rf "$work/b"; mkdir -p "$work/b"
  cp -R "$out/MeowTailnet.xcframework" "$work/b/"; cp "$out/BUILD-INFO.txt" "$work/b/"
}
xcf="$work/b/MeowTailnet.xcframework"
mac_fw="$xcf/macos-arm64_x86_64/MeowTailnet.framework/Versions/A"

fresh
"$here/verify-framework.sh" "$work/b" >/dev/null || { echo "error: the intact copy does not verify" >&2; exit 1; }
sed -i '' 's/^patch 0002-listener-cleanup.patch .*/patch 0002-listener-cleanup.patch 0000/' "$work/b/BUILD-INFO.txt"
caught "a build without the pinned listener patch" "$here/verify-framework.sh" "$work/b"
# Same length, so the Mach-O stays well formed and only the patched function's name is gone.
fresh; perl -0777 -pi -e 's/main\.recvAcceptRecord/main.recvAcceptRecorX/g' "$mac_fw/MeowTailnet"
caught "a build that records the fd patch without its code" "$here/verify-framework.sh" "$work/b"
fresh; perl -0777 -pi -e 's/tailscale\.com\/logtail\/filch\.\(\*Filch\)\.Close/tailscale.com\/logtail.(*Logger).sendLocked/' \
  "$xcf/ios-arm64/MeowTailnet.framework/MeowTailnet"
caught "a build with logtail's uploader" "$here/verify-framework.sh" "$work/b"
fresh; sed -i '' 's/ts_omit_logtail,//' "$work/b/BUILD-INFO.txt"
caught "a build with log upload" "$here/verify-framework.sh" "$work/b"
fresh; printf '\n' >> "$xcf/ios-arm64/MeowTailnet.framework/PrivacyInfo.xcprivacy"
caught "a changed privacy manifest" "$here/verify-framework.sh" "$work/b"
fresh; printf '\n==== example.com/unlisted v1.0.0\n\nlicense\n' >> "$mac_fw/Resources/NOTICES.txt"
caught "notices for a module outside the build" "$here/verify-framework.sh" "$work/b"
fresh; lipo -thin arm64 "$mac_fw/MeowTailnet" -output "$work/thin" && cp "$work/thin" "$mac_fw/MeowTailnet"
caught "a macOS slice without x86_64" "$here/verify-framework.sh" "$work/b"

# An app with the build embedded, as Xcode's build phase does it.
fresh
mkdir -p "$work/src/build" "$work/products/Fake.app/Contents/MacOS" "$work/empty"
ln -s "$work/b" "$work/src/build/tailscale"
printf 'int main(void){return 0;}\n' > "$work/main.c"
xcrun clang -mmacosx-version-min=12.0 "$work/main.c" -o "$work/products/Fake.app/Contents/MacOS/Fake"
plutil -create xml1 "$work/products/Fake.app/Contents/Info.plist"
plutil -insert CFBundleExecutable -string Fake "$work/products/Fake.app/Contents/Info.plist"
plutil -insert LSMinimumSystemVersion -string 12.0 "$work/products/Fake.app/Contents/Info.plist"
cp -R "$work/products/Fake.app" "$work/products/Plain.app"
embed() {   # APP SRCROOT [VAR=VALUE...]
  local app=$1 src=$2; shift 2
  env SRCROOT="$src" TARGET_BUILD_DIR="$work/products" FRAMEWORKS_FOLDER_PATH="$app/Contents/Frameworks" \
    PLATFORM_NAME=macosx CODE_SIGNING_ALLOWED=NO "$@" "$here/embed-framework.sh"
}
embed Fake.app "$work/src" >/dev/null 2>&1
embed Plain.app "$work/empty" >/dev/null 2>&1
app="$work/products/Fake.app"
"$here/verify-app-bundle.sh" present "$app" "$work/b" >/dev/null || { echo "error: the intact app does not verify" >&2; exit 1; }
"$here/verify-app-bundle.sh" absent "$work/products/Plain.app" >/dev/null || { echo "error: the plain app does not verify" >&2; exit 1; }
caught "a required framework that is missing" embed Plain.app "$work/empty" MEOW_REQUIRE_TAILNET=YES
caught "the framework in an app built without it" "$here/verify-app-bundle.sh" absent "$app"
caught "an app without the framework" "$here/verify-app-bundle.sh" present "$work/products/Plain.app" "$work/b"
caught "an unsigned app in a signed release check" env MEOW_TAILNET_REQUIRE_SIGNED=YES \
  "$here/verify-app-bundle.sh" present "$app" "$work/b"
caught "an app built for another platform" env MEOW_TAILNET_PLATFORM=iphoneos \
  "$here/verify-app-bundle.sh" present "$app" "$work/b"
cp -R "$app" "$work/headers.app"; mkdir -p "$work/headers.app/Contents/Frameworks/MeowTailnet.framework/Versions/A/Headers"
caught "headers left in the embedded framework" "$here/verify-app-bundle.sh" present "$work/headers.app" "$work/b"
cp -R "$app" "$work/swapped.app"
cp "$xcf/ios-arm64-simulator/MeowTailnet.framework/MeowTailnet" "$work/swapped.app/Contents/Frameworks/MeowTailnet.framework/Versions/A/MeowTailnet"
caught "a binary other than the verified slice" "$here/verify-app-bundle.sh" present "$work/swapped.app" "$work/b"
cp -R "$app" "$work/linked.app"
xcrun clang -mmacosx-version-min=13.0 "$work/main.c" -F "$xcf/macos-arm64_x86_64" -framework MeowTailnet \
  -o "$work/linked.app/Contents/MacOS/Fake"
caught "an app that links MeowTailnet" "$here/verify-app-bundle.sh" present "$work/linked.app" "$work/b"
echo "ok packaging checks: $passed damaged builds caught, intact ones pass"
