#!/usr/bin/env bash
# Verifies one release DMG before anything is published, against the
# published baseline (published-baseline.sh output). Needs no secrets.
#  - DMG: checksum-valid image; Developer ID-signed, notarized and stapled
#    (REQUIRE_SIGNED_DMG=0 accepts an unsigned container, as the manual path
#    ships);
#  - app: bundle id, version and build as planned; valid deep signature;
#    every Mach-O Developer ID (pinned team), hardened runtime, secure
#    timestamp, no get-task-allow; Gatekeeper "Notarized Developer ID";
#    stapled ticket;
#  - continuity: satisfies the published app's designated requirement (what
#    TCC, the Keychain and Sparkle evaluate) and has its exact entitlements;
#    ships the published SUPublicEDKey and the live feed URL; signed feeds
#    and pre-extraction verification stay required;
#  - integrated Tailscale (ADR-003): with MEOW_TAILNET_REFERENCE (a verified
#    MeowTailnet build kept outside any build directory, from the candidate's
#    tailnet-framework archive), the framework in THIS DMG's app must be that
#    build's macOS slice (scripts/tailscale/verify-shipped-app.sh). An app
#    that carries MeowTailnet with no reference fails, unless the caller
#    proved the DMG is byte-identical to a candidate DMG verified that way
#    (MEOW_TAILNET_CHECKED_BY_DIGEST=1, release-publish.yml).
# Usage: verify-mac-artifact.sh <dmg> <sender|receiver> <version> <build> <baseline dir>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=baseline.env
. "$here/baseline.env"
dmg=${1:?usage: verify-mac-artifact.sh <dmg> <sender|receiver> <version> <build> <baseline dir>}
role=${2:?}; version=${3:?}; build=${4:?}; baseline=${5:?}
select_app "$role"
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1: $2"; else echo "::error::$1: got '$2', expected '$3'"; failures=$((failures + 1)); fi; }
mount_point=
cleanup() { if [ -n "$mount_point" ]; then hdiutil detach "$mount_point" -quiet || true; fi; }
trap cleanup EXIT

echo "## $dmg ($role $version, build $build)"
hdiutil verify "$dmg" >/dev/null 2>&1 && echo "ok   DMG checksum valid" || { echo "::error::DMG checksum invalid"; failures=$((failures + 1)); }
if [ "${REQUIRE_SIGNED_DMG:-1}" != 0 ]; then
  dmg_info=$(codesign -dvvv "$dmg" 2>&1 || true)
  check "DMG team" "$(sed -n 's/^TeamIdentifier=//p' <<< "$dmg_info")" "$TEAM_ID"
  check "DMG Gatekeeper" "$(spctl -a -t open --context context:primary-signature -vv "$dmg" 2>&1 | sed -n 's/^source=//p')" "Notarized Developer ID"
  xcrun stapler validate "$dmg" >/dev/null 2>&1 && echo "ok   DMG ticket stapled" || { echo "::error::DMG has no stapled ticket"; failures=$((failures + 1)); }
fi

mount_point=$(hdiutil attach -readonly -nobrowse -noautoopen "$dmg" | awk -F'\t' '/\/Volumes\//{print $NF}')
app="$mount_point/$APP"
[ -d "$app" ] || { echo "::error::$APP not found in the DMG"; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist" 2>/dev/null || echo "<unset>"; }
check "bundle id" "$(plist CFBundleIdentifier)" "$BUNDLE_ID"
check "version" "$(plist CFBundleShortVersionString)" "$version"
check "build" "$(plist CFBundleVersion)" "$build"
check "SUPublicEDKey (published key)" "$(plist SUPublicEDKey)" "$(cat "$baseline/$role.key")"
check "SUFeedURL" "$(plist SUFeedURL)" "$LIVE_FEED_BASE/$FEED"
check "SURequireSignedFeed" "$(plist SURequireSignedFeed)" "true"
check "SUVerifyUpdateBeforeExtraction" "$(plist SUVerifyUpdateBeforeExtraction)" "true"

codesign --verify --deep --strict "$app" && echo "ok   codesign --verify --deep --strict" || { echo "::error::invalid code signature"; failures=$((failures + 1)); }
if codesign --verify --strict -R="$(cat "$baseline/$role.dr")" "$app" 2>/dev/null; then
  echo "ok   satisfies the published $BASELINE_TAG designated requirement"
else
  echo "::error::does not satisfy the published $BASELINE_TAG designated requirement (TCC, Keychain and Sparkle continuity)"; failures=$((failures + 1))
fi
entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert json -o - -)
if python3 -c 'import json,sys; sys.exit(json.loads(sys.argv[1]) != json.load(open(sys.argv[2])))' "$entitlements" "$baseline/$role.entitlements.json"; then
  echo "ok   entitlements identical to $BASELINE_TAG"
else
  echo "::error::entitlements differ from $BASELINE_TAG: $entitlements"; failures=$((failures + 1))
fi
check "Gatekeeper" "$(spctl -a -t exec -vv "$app" 2>&1 | sed -n 's/^source=//p')" "Notarized Developer ID"
xcrun stapler validate "$app" >/dev/null 2>&1 && echo "ok   app ticket stapled" || { echo "::error::app has no stapled ticket"; failures=$((failures + 1)); }

# Every Mach-O, every architecture of it (codesign shows only the host's by default). A failed
# traversal or inspection is a failure, not an empty result.
files=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/verify-mac-files.XXXXXX")
find "$app" -type f -print0 > "$files" || { echo "::error::could not list the app's files"; exit 1; }
machos=0
while IFS= read -r -d '' f; do
  kind=$(file -b "$f") || { echo "::error::${f#"$app"/}: file failed"; failures=$((failures + 1)); continue; }
  [[ "$kind" == *Mach-O* ]] || continue
  machos=$((machos + 1)); rel=${f#"$app"/}
  archs=$(lipo -archs "$f" 2>/dev/null) && [ -n "$archs" ] || { echo "::error::$rel: lipo cannot read its architectures"; failures=$((failures + 1)); continue; }
  for arch in $archs; do
    info=$(codesign -dvvv --architecture "$arch" "$f" 2>&1) || { echo "::error::$rel ($arch): not signed"; failures=$((failures + 1)); continue; }
    grep -q "^Authority=Developer ID Application: .*($TEAM_ID)\$" <<< "$info" || { echo "::error::$rel ($arch): not Developer ID $TEAM_ID"; failures=$((failures + 1)); }
    grep -q '^CodeDirectory .*flags=0x[0-9a-f]*(.*runtime' <<< "$info" || { echo "::error::$rel ($arch): no hardened runtime"; failures=$((failures + 1)); }
    grep -q '^Timestamp=' <<< "$info" || { echo "::error::$rel ($arch): no secure timestamp"; failures=$((failures + 1)); }
    ents=$(codesign -d --entitlements - --xml --architecture "$arch" "$f" 2>/dev/null || true)
    if grep -q get-task-allow <<< "$ents"; then echo "::error::$rel ($arch): get-task-allow"; failures=$((failures + 1)); fi
  done
done < "$files"
rm -f "$files"
echo "ok   checked $machos Mach-O files"

# Integrated Tailscale: MeowTailnet in THIS DMG's app against the verified build (or the digest
# proof); a source without the script must not ship it, and a caller that gave a reference needs it.
if [ -x "$here/../tailscale/verify-shipped-app.sh" ]; then
  if tailnet=$("$here/../tailscale/verify-shipped-app.sh" "$app"); then echo "ok   ${tailnet#ok }"
  else echo "::error::MeowTailnet check failed (see above)"; failures=$((failures + 1)); fi
elif [ -n "${MEOW_TAILNET_REFERENCE:-}" ]; then
  echo "::error::a MeowTailnet reference was given, but scripts/tailscale/verify-shipped-app.sh is missing"; failures=$((failures + 1))
else
  found=$(find "$app" -iname '*MeowTailnet*' -print -quit) || { echo "::error::could not search the app for MeowTailnet"; exit 1; }
  if [ -n "$found" ]; then echo "::error::the app carries MeowTailnet, but this source cannot verify it"; failures=$((failures + 1)); fi
fi
# The candidate's own source checks the notices its apps carry (release-mac.yml). Publishing and
# recovery run on the bytes checked there, maybe from a later source with other notices.
if [ "${MEOW_CHECK_NOTICES:-}" = 1 ]; then
  if notices=$(python3 "$here/../ci/third_party_notices.py" app "$app"); then echo "ok   ${notices#ok }"
  else echo "$notices"; failures=$((failures + 1)); fi
fi
echo "sha256 $(shasum -a 256 "$dmg" | cut -c1-64)  $(basename "$dmg")"
[ "$failures" = 0 ] || { echo "::error::$failures check(s) failed for $dmg"; exit 1; }
echo "verify-mac-artifact: PASS"
