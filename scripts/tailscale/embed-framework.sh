#!/bin/bash
# Xcode build phase of the app targets: embeds MeowTailnet.framework (integrated Tailscale,
# ADR-003) when this checkout has built it, and signs it with the app's identity.
#
#   scripts/tailscale/build-libtailscale.sh build/tailscale xcframework
#
# Without build/tailscale/MeowTailnet.xcframework the app builds as before and Remote Access says
# integrated Tailscale is not in this build; the manual route works either way. The apps never
# link the framework: they load it only when the person turns the option on (TailnetLibrary).
#
# MEOW_REQUIRE_TAILNET=YES (the release builds and CI's framework-enabled job set it, as an
# environment variable or build setting) makes a missing framework an error, so a build meant to
# include integrated Tailscale can't quietly ship without it.
set -euo pipefail

xcframework="$SRCROOT/build/tailscale/MeowTailnet.xcframework"
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/MeowTailnet.framework"

if [[ ! -d "$xcframework" ]]; then
  if [[ "${MEOW_REQUIRE_TAILNET:-NO}" == YES ]]; then
    echo "error: MEOW_REQUIRE_TAILNET=YES but $xcframework is missing (scripts/tailscale/build-libtailscale.sh)" >&2
    exit 1
  fi
  rm -rf "$destination"
  echo "note: integrated Tailscale is not in this build (no build/tailscale/MeowTailnet.xcframework)"
  exit 0
fi

case "$PLATFORM_NAME" in
  macosx) slice=macos-arm64_x86_64 ;;
  iphoneos) slice=ios-arm64 ;;
  iphonesimulator) slice=ios-arm64-simulator ;;
  *) echo "error: MeowTailnet has no slice for $PLATFORM_NAME" >&2; exit 1 ;;
esac
source="$xcframework/$slice/MeowTailnet.framework"
[[ -d "$source" ]] || { echo "error: $source is missing; rebuild the xcframework" >&2; exit 1; }

mkdir -p "$(dirname "$destination")"
rm -rf "$destination"
ditto "$source" "$destination"
# Headers and the module map are for building against it; the app only loads it.
if [[ "$PLATFORM_NAME" == macosx ]]; then
  rm -rf "$destination/Headers" "$destination/Modules" \
    "$destination/Versions/A/Headers" "$destination/Versions/A/Modules"
else
  rm -rf "$destination/Headers" "$destination/Modules"
fi

# Removing them changed the sealed bundle, so it is always signed again: with the app's identity
# when the build signs, otherwise ad hoc (an unsigned development build), so the nested code
# verifies either way.
if [[ "${CODE_SIGNING_ALLOWED:-YES}" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
  timestamp=--timestamp=none
  [[ "${ACTION:-build}" == install ]] && timestamp=--timestamp
  # The hardened runtime flag, as on every Mach-O of a notarized Mac app (verify-mac-artifact.sh).
  runtime=(); [[ "$PLATFORM_NAME" == macosx ]] && runtime=(--options runtime)
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" $timestamp ${runtime[@]+"${runtime[@]}"} "$destination"
else
  codesign --force --sign - --timestamp=none "$destination"
fi
codesign --verify --strict "$destination"
