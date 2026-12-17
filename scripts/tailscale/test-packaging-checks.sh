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
# The cases set these themselves; a caller's (CI exports MEOW_TAILNET_REFERENCE) would change them.
unset MEOW_TAILNET_REFERENCE MEOW_TAILNET_CHECKED_BY_DIGEST
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/packaging-checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
passed=0
caught() {   # NAME COMMAND...: the command must fail
  local name=$1; shift
  local reason
  if reason=$("$@" 2>&1 >/dev/null); then echo "error: not caught: $name" >&2; exit 1; fi
  passed=$((passed + 1)); echo "caught: $name: $(grep -m1 'error' <<<"$reason" | cut -c1-140)"
}
caught_with() {   # NAME PATTERN COMMAND...: the command must fail with a message matching PATTERN
  local name=$1 pattern=$2; shift 2
  local reason
  if reason=$("$@" 2>&1 >/dev/null); then echo "error: not caught: $name" >&2; exit 1; fi
  grep -qE "$pattern" <<<"$reason" || { echo "error: $name failed for another reason: $reason" >&2; exit 1; }
  passed=$((passed + 1)); echo "caught: $name: $(grep -m1 -E "$pattern" <<<"$reason" | cut -c1-140)"
}
fresh() {   # a copy of the build in $work/b
  rm -rf "$work/b"; mkdir -p "$work/b"
  cp -R "$out/MeowTailnet.xcframework" "$work/b/"; cp "$out/BUILD-INFO.txt" "$work/b/"
}
xcf="$work/b/MeowTailnet.xcframework"
mac_fw="$xcf/macos-arm64_x86_64/MeowTailnet.framework/Versions/A"
# Records the copy's current binaries in its BUILD-INFO.txt, as a build that made them would: a
# case that changes a binary then reaches the check it is for, not the digest check.
redigest() {
  local id binary notices
  for id in macos-arm64_x86_64 ios-arm64 ios-arm64-simulator; do
    binary="$xcf/$id/MeowTailnet.framework/MeowTailnet" notices="$xcf/$id/MeowTailnet.framework/NOTICES.txt"
    [[ "$id" != macos-* ]] || binary="$xcf/$id/MeowTailnet.framework/Versions/A/MeowTailnet" \
      notices="$xcf/$id/MeowTailnet.framework/Versions/A/Resources/NOTICES.txt"
    sed -i '' "s|^slice $id .*|slice $id $(shasum -a 256 "$binary" | cut -d' ' -f1)|" "$work/b/BUILD-INFO.txt"
    sed -i '' "s|^notices $id .*|notices $id $(shasum -a 256 "$notices" | cut -d' ' -f1)|" "$work/b/BUILD-INFO.txt"
  done
}

fresh
"$here/verify-framework.sh" "$work/b" >/dev/null || { echo "error: the intact copy does not verify" >&2; exit 1; }
sed -i '' 's/^patch 0002-listener-cleanup.patch .*/patch 0002-listener-cleanup.patch 0000/' "$work/b/BUILD-INFO.txt"
caught "a build without the pinned listener patch" "$here/verify-framework.sh" "$work/b"
# Same length, so the Mach-O stays well formed and only the patched function's name is gone.
fresh; perl -0777 -pi -e 's/main\.recvAcceptRecord/main.recvAcceptRecorX/g' "$mac_fw/MeowTailnet"; redigest
caught_with "a build that records the fd patch without its code" "lacks main.recvAcceptRecord" "$here/verify-framework.sh" "$work/b"
fresh; perl -0777 -pi -e 's/tailscale\.com\/logtail\/filch\.\(\*Filch\)\.Close/tailscale.com\/logtail.(*Logger).sendLocked/' \
  "$xcf/ios-arm64/MeowTailnet.framework/MeowTailnet"; redigest
caught "a build with logtail's uploader" "$here/verify-framework.sh" "$work/b"
fresh; sed -i '' 's/ts_omit_logtail,//' "$work/b/BUILD-INFO.txt"
caught "a build with log upload" "$here/verify-framework.sh" "$work/b"
fresh; printf '\n' >> "$xcf/ios-arm64/MeowTailnet.framework/PrivacyInfo.xcprivacy"
caught "a changed privacy manifest" "$here/verify-framework.sh" "$work/b"
fresh; printf '\n==== example.com/unlisted v1.0.0\n\n---- LICENSE\n\nlicense\n' >> "$mac_fw/Resources/NOTICES.txt"; redigest
caught_with "notices for a module outside the build" "which BUILD-INFO.txt doesn't" "$here/verify-framework.sh" "$work/b"
fresh; printf '\n' >> "$xcf/ios-arm64/MeowTailnet.framework/NOTICES.txt"
caught_with "notices changed after BUILD-INFO.txt was written" "ios-arm64: NOTICES.txt is not the one BUILD-INFO.txt records" \
  "$here/verify-framework.sh" "$work/b"
fresh; lipo -thin arm64 "$mac_fw/MeowTailnet" -output "$work/thin" && cp "$work/thin" "$mac_fw/MeowTailnet"; redigest
caught "a macOS slice without x86_64" "$here/verify-framework.sh" "$work/b"
# BUILD-INFO.txt from one run beside a slice from another (a platform-only rebuild, a stale cache).
fresh; perl -0777 -pi -e 's/main\.recvAcceptRecord/main.recvAcceptRecorX/g' "$xcf/ios-arm64-simulator/MeowTailnet.framework/MeowTailnet"
caught_with "a slice changed after BUILD-INFO.txt was written" "not the one BUILD-INFO.txt records" "$here/verify-framework.sh" "$work/b"
fresh; sed -i '' '/^slice ios-arm64 /d' "$work/b/BUILD-INFO.txt"
caught_with "a BUILD-INFO.txt without a slice's digest" "ios-arm64: the binary is not the one" "$here/verify-framework.sh" "$work/b"
fresh; printf '\377 Go buildinf:\010\002' >> "$xcf/ios-arm64-simulator/MeowTailnet.framework/MeowTailnet"; redigest
caught_with "a slice with a second Go build info header" "2 Go build info headers" "$here/verify-framework.sh" "$work/b"
fresh; perl -0777 -pi -e 's/\n==== filippo\.io\/edwards25519 .*?(?=\n==== )//s' "$mac_fw/Resources/NOTICES.txt"; redigest
caught_with "notices without a module the binary links" "links filippo.io/edwards25519 v1.2.0, which NOTICES.txt doesn't cover" "$here/verify-framework.sh" "$work/b"
fresh; perl -0777 -pi -e 's/(\n==== filippo\.io\/edwards25519 [^\n]*\n).*?(?=\n==== )/$1\n/s' "$mac_fw/Resources/NOTICES.txt"; redigest
caught_with "notices with a module but no license file" "NOTICES.txt has an empty section" "$here/verify-framework.sh" "$work/b"
fresh; perl -0777 -pi -e 's/(\n==== filippo\.io\/edwards25519 [^\n]*\n\n---- LICENSE\n).*?(?=\n==== )/$1\n/s' "$mac_fw/Resources/NOTICES.txt"; redigest
caught_with "notices with an empty license" "NOTICES.txt has an empty section: ---- LICENSE" "$here/verify-framework.sh" "$work/b"
# The text itself, against the sources where the framework was built (check-notices.sh). A copy
# that verify-framework.sh accepts, since its digests are re-recorded: only the comparison can tell.
# CI's restored framework has no sources; release-framework.sh always does, and requires these cases.
if [[ ! -d "$out/.work" ]]; then
  [[ "${MEOW_REQUIRE_NOTICE_SOURCES:-}" != YES ]] || { echo "error: $out/.work is missing: run where the framework was built" >&2; exit 1; }
  echo "skipped: the notice text cases (no build sources in $out; its notices were checked when it was built)"
else
fresh; ln -s "$out/.work" "$work/b/.work"
"$here/check-notices.sh" "$work/b" >/dev/null || { echo "error: the intact copy's notices do not check" >&2; exit 1; }
perl -0777 -pi -e 's/\n---- internal\/snapref\/LICENSE\n.*?(?=\n(---- |==== ))//s' "$mac_fw/Resources/NOTICES.txt"
codesign --force --sign - --timestamp=none "$xcf/macos-arm64_x86_64/MeowTailnet.framework" >/dev/null 2>&1; redigest
"$here/verify-framework.sh" "$work/b" >/dev/null || { echo "error: the copy without snapref's license must pass verify-framework.sh" >&2; exit 1; }
caught_with "notices without a vendored package's own license" "missing \['github.com/klauspost/compress v[^:]*: internal/snapref/LICENSE'\]" "$here/check-notices.sh" "$work/b"
fresh; ln -s "$out/.work" "$work/b/.work"
perl -0777 -pi -e 's/(\n==== golang\.org\/x\/crypto [^\n]*\n\n---- LICENSE\n\n)Copyright/$1Copyleft/s' "$xcf/ios-arm64/MeowTailnet.framework/NOTICES.txt"; redigest
caught_with "notices with a license text that is not the module's" "ios-arm64: NOTICES.txt is not the license text.*first difference in 'LICENSE'" \
  "$here/check-notices.sh" "$work/b"
fresh; ln -s "$out/.work" "$work/b/.work"
perl -0777 -pi -e 's/\n---- PATENTS\n.*?(?=\n(---- |==== ))//s' "$xcf/ios-arm64-simulator/MeowTailnet.framework/NOTICES.txt"; redigest
caught_with "notices without Go's patent grant" "ios-arm64-simulator: NOTICES.txt is not the license text.*missing \['Go \(runtime and standard library\) [0-9.]+: PATENTS'\]" \
  "$here/check-notices.sh" "$work/b"
fi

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
# A team signature reserves more __LINKEDIT than an ad-hoc one, and removing it keeps that vmsize:
# that field alone may differ (macho_code.py), and nothing else.
cp "$xcf/macos-arm64_x86_64/MeowTailnet.framework/Versions/A/MeowTailnet" "$work/signed-slice"
cp "$work/signed-slice" "$work/plain-slice"; codesign --remove-signature "$work/plain-slice"
python3 -I - "$here" "$work/plain-slice" "$work/signed-slice" <<'PY' || { echo "error: the __LINKEDIT comparison cases failed" >&2; exit 1; }
import struct, sys
sys.path.insert(0, sys.argv[1])
import macho_code as m
plain, signed = open(sys.argv[2], "rb").read(), open(sys.argv[3], "rb").read()
offsets = m.linkedit_vmsize_offsets(plain)
assert len(offsets) == 2, "both architectures"
def edit(change):
    out = bytearray(plain)
    for o in offsets:
        vmsize, filesize = struct.unpack_from("<Q", out, o)[0], struct.unpack_from("<Q", out, o + 16)[0]
        struct.pack_into("<Q", out, o, change(vmsize, filesize))
    return bytes(out)
assert m.same_code(plain, plain) is None
assert m.same_code(edit(lambda v, f: v + 0x4000), plain) is None, "a larger signature reservation"
assert m.same_code(edit(lambda v, f: f - 1), plain), "vmsize below the file size"
assert m.same_code(edit(lambda v, f: f + (2 << 20)), plain), "a reservation no signature needs"
vmaddr = bytearray(plain); vmaddr[offsets[0] - 1] ^= 1
assert m.same_code(bytes(vmaddr), plain), "__LINKEDIT's address"
code = bytearray(plain); code[0x5000] ^= 1
assert m.same_code(bytes(code), plain), "a code byte"
assert m.same_code(signed, plain), "a signature left in place"
assert m.same_code(plain[:-1] + b"\0", plain[:-1]), "a different size"
PY
cp -R "$app" "$work/linked.app"
xcrun clang -mmacosx-version-min=13.0 "$work/main.c" -F "$xcf/macos-arm64_x86_64" -framework MeowTailnet \
  -o "$work/linked.app/Contents/MacOS/Fake"
caught "an app that links MeowTailnet" "$here/verify-app-bundle.sh" present "$work/linked.app" "$work/b"

# The app as it ships: re-signed (as signing does: the framework, then the app, with the hardened
# runtime), packed into a DMG and checked mounted read-only, the way verify-mac-artifact.sh checks
# a release DMG (verify-shipped-app.sh). Ad-hoc signatures stand in for Developer ID here.
sign_app() {   # APP: sign the framework, then the app, as a signed export has them
  local fw="$1/Contents/Frameworks/MeowTailnet.framework"
  # A damaged bundle may refuse a signature; the check must then catch it unsigned.
  if [[ -d "$fw" ]]; then codesign -f -s - --options runtime --timestamp=none "$fw" >/dev/null 2>&1 || true; fi
  codesign -f -s - --options runtime --timestamp=none "$1" >/dev/null 2>&1 || true
}
mounts=()
detach_all() { local m; for m in ${mounts[@]+"${mounts[@]}"}; do hdiutil detach "$m" -quiet -force || true; done; }
trap 'detach_all; rm -rf "$work"' EXIT
can_mount=
dmg_app() {   # NAME SOURCE_APP: pack SOURCE_APP into NAME.dmg and mount it; sets $mounted (the app)
  local name=$1 src=$2 try
  rm -rf "$work/dmgsrc-$name"; mkdir -p "$work/dmgsrc-$name"
  ditto "$src" "$work/dmgsrc-$name/Fake.app"
  if [[ -z $can_mount ]]; then
    image_step "creating the probe DMG" \
      hdiutil create -ov -fs HFS+ -format UDZO -volname probe -srcfolder "$work/dmgsrc-$name" "$work/probe.dmg"
    mkdir -p "$work/mnt-probe"; mounts+=("$work/mnt-probe")
    can_mount=no
    for try in 1 2 3; do   # CI tries three times, as image_step does; a local shell once
      if hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$work/mnt-probe" "$work/probe.dmg" >/dev/null 2>"$work/attach.err"; then
        can_mount=yes; break
      fi
      [[ -n ${CI:-} && $try != 3 ]] || break
      echo "note: attaching the probe DMG failed (try $try): $(tr '\n' ' ' < "$work/attach.err" | cut -c1-200)" >&2
      sleep $((try * 3))
    done
    if [[ $can_mount == yes ]]; then
      hdiutil detach "$work/mnt-probe" -force >/dev/null || true   # EXIT tries again if this fails
    else
      # CI must check real DMGs; a sandboxed local shell may not attach disk images.
      [[ -z ${CI:-} ]] || { cat "$work/attach.err" >&2; image_diagnostics; echo "error: cannot attach a disk image in CI" >&2; exit 1; }
      echo "note: this shell cannot attach disk images ($(tr -d '\n' < "$work/attach.err" | cut -c1-80)): checking unmounted copies"
    fi
  fi
  if [[ $can_mount == no ]]; then mounted="$work/dmgsrc-$name/Fake.app"; return; fi
  image_step "creating the $name DMG" \
    hdiutil create -ov -fs HFS+ -format UDZO -volname "$name" -srcfolder "$work/dmgsrc-$name" "$work/$name.dmg"
  attach_dmg "$name"
}
attach_dmg() {   # NAME: mount NAME.dmg read-only at mnt-NAME; sets $mounted (the app)
  [[ $can_mount == yes ]] || { mounted="$work/dmgsrc-$1/Fake.app"; return 0; }
  mkdir -p "$work/mnt-$1"; mounts+=("$work/mnt-$1")   # registered first: EXIT detaches a half-made mount
  image_step "attaching the $1 DMG" \
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$work/mnt-$1" "$work/$1.dmg"
  mounted="$work/mnt-$1/Fake.app"
  still_mounted "$1"
}
# Making and attaching an image is setup, not a check: hosted runners fail one now and then
# (silently, with -quiet), so each is tried three times, its error shown. The checks run once.
image_step() {   # WHAT COMMAND...
  local what=$1 try; shift
  for try in 1 2 3; do
    "$@" >/dev/null 2>"$work/image-step.err" && return 0
    echo "note: $what failed (try $try): $(tr '\n' ' ' < "$work/image-step.err" | cut -c1-200)" >&2
    [[ $try == 3 ]] || sleep $((try * 3))
  done
  image_diagnostics
  echo "error: $what failed three times" >&2
  exit 1
}
image_diagnostics() {
  { hdiutil info; mount
    log show --last 5m --style compact \
      --predicate 'process == "diskarbitrationd" OR process BEGINSWITH "diskimage"' | tail -n 80
  } >&2 2>&1 || true
}
# A case on a DMG counts only while the image is still mounted: a mount that went away fails the
# check for the wrong reason ("not a Mac app"). Hosted runners have dropped one mid-run, so every
# image, the intact ones too, stays attached only while its own cases are checked.
still_mounted() {   # NAME: the DMG mounted as NAME must still show its app
  [[ $can_mount == yes ]] || return 0
  [[ -d "$work/mnt-$1/Fake.app/Contents" ]] && return 0
  echo "error: the $1 DMG's mount at $work/mnt-$1 went away during the test" >&2
  image_diagnostics
  exit 1
}
done_dmg() {   # NAME: its case was checked with the image mounted; detach it
  still_mounted "$1"
  [[ $can_mount == yes ]] || return 0
  hdiutil detach "$work/mnt-$1" -quiet -force || true
}
shipped() { MEOW_TAILNET_REFERENCE="$work/b" "$here/verify-shipped-app.sh" "$@"; }
ref() {   # a reference kept apart from the build that was embedded
  rm -rf "$work/ref"; mkdir -p "$work/ref"
  cp -R "$out/MeowTailnet.xcframework" "$work/ref/"; cp "$out/BUILD-INFO.txt" "$work/ref/"
}
ref; fresh
cp -R "$app" "$work/signed.app"; sign_app "$work/signed.app"
dmg_app good "$work/signed.app"; good=$mounted
if ! intact=$(MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$good" 2>&1); then
  still_mounted good; printf '%s\n' "$intact" >&2; echo "error: the intact signed DMG does not verify" >&2; exit 1
fi
cp -R "$work/products/Plain.app" "$work/plain-signed.app"; sign_app "$work/plain-signed.app"
dmg_app plain "$work/plain-signed.app"; plain=$mounted
"$here/verify-shipped-app.sh" "$plain" >/dev/null || { still_mounted plain; echo "error: a DMG without MeowTailnet and no reference fails" >&2; exit 1; }
caught "a DMG app with MeowTailnet and no reference" "$here/verify-shipped-app.sh" "$good"
caught "a DMG app without the framework" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$plain"
still_mounted good; done_dmg plain
cp -R "$work/ref" "$work/ref-damaged"
printf 'x' >> "$work/ref-damaged/MeowTailnet.xcframework/macos-arm64_x86_64/MeowTailnet.framework/Versions/A/Resources/PrivacyInfo.xcprivacy"
caught "a DMG checked against a damaged reference" env MEOW_TAILNET_REFERENCE="$work/ref-damaged" "$here/verify-shipped-app.sh" "$good"
done_dmg good
fw_bin=Contents/Frameworks/MeowTailnet.framework/Versions/A/MeowTailnet
cp -R "$work/signed.app" "$work/replaced.app"
cp "$xcf/ios-arm64-simulator/MeowTailnet.framework/MeowTailnet" "$work/replaced.app/$fw_bin"; sign_app "$work/replaced.app"
dmg_app replaced "$work/replaced.app"
caught "a DMG whose framework binary was replaced, then re-signed" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg replaced
cp -R "$work/signed.app" "$work/patched.app"
perl -0777 -pi -e 's/main\.recvAcceptRecord/main.recvAcceptRecorX/' "$work/patched.app/$fw_bin"; sign_app "$work/patched.app"
dmg_app patched "$work/patched.app"
caught "a DMG whose framework code was changed, then re-signed" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg patched
cp -R "$work/signed.app" "$work/truncated.app"
head -c 1048576 "$work/signed.app/$fw_bin" > "$work/truncated.app/$fw_bin"
dmg_app truncated "$work/truncated.app"
caught "a DMG with a damaged framework binary" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg truncated
cp -R "$work/signed.app" "$work/tampered.app"
printf '\n' >> "$work/tampered.app/Contents/Frameworks/MeowTailnet.framework/Versions/A/Resources/NOTICES.txt"
dmg_app tampered "$work/tampered.app"
caught "a DMG whose notices changed after signing" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg tampered
cp -R "$work/signed.app" "$work/misplaced.app"
mkdir -p "$work/misplaced.app/Contents/Resources"
mv "$work/misplaced.app/Contents/Frameworks/MeowTailnet.framework" "$work/misplaced.app/Contents/Resources/"
sign_app "$work/misplaced.app"
dmg_app misplaced "$work/misplaced.app"
caught "a DMG with the framework outside Contents/Frameworks" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg misplaced
cp -R "$work/signed.app" "$work/flat.app"
fwd="$work/flat.app/Contents/Frameworks/MeowTailnet.framework"
rm "$fwd/MeowTailnet" && cp "$fwd/Versions/A/MeowTailnet" "$fwd/MeowTailnet"; sign_app "$work/flat.app"
dmg_app flat "$work/flat.app"
caught "a DMG whose framework lost its versioned layout" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg flat
cp -R "$work/signed.app" "$work/noruntime.app"
codesign -f -s - --timestamp=none "$work/noruntime.app/Contents/Frameworks/MeowTailnet.framework" >/dev/null 2>&1
codesign -f -s - --options runtime --timestamp=none "$work/noruntime.app" >/dev/null 2>&1
dmg_app noruntime "$work/noruntime.app"
caught "a DMG whose framework lacks the hardened runtime" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg noruntime
# The runtime on the host's architecture only: the x86_64 slice from the copy signed without it.
cp -R "$work/signed.app" "$work/mixed.app"
lipo -thin arm64 "$work/signed.app/$fw_bin" -output "$work/mixed-arm64"
lipo -thin x86_64 "$work/noruntime.app/$fw_bin" -output "$work/mixed-x86_64"
lipo -create "$work/mixed-arm64" "$work/mixed-x86_64" -output "$work/mixed.app/$fw_bin"
codesign -f -s - --options runtime --timestamp=none "$work/mixed.app" >/dev/null 2>&1
dmg_app mixed "$work/mixed.app"
caught_with "a DMG whose framework lacks the hardened runtime on x86_64 only" "x86_64 code is signed without the hardened runtime" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg mixed
dmg_app unsigned "$app"
caught "an unsigned app in a DMG" env MEOW_TAILNET_REFERENCE="$work/ref" "$here/verify-shipped-app.sh" "$mounted"
done_dmg unsigned
attach_dmg good; good=$mounted   # the same intact image, attached again
ok_digest=$(MEOW_TAILNET_CHECKED_BY_DIGEST=1 "$here/verify-shipped-app.sh" "$good") ||
  { still_mounted good; echo "error: the digest-proven path refuses an intact DMG" >&2; exit 1; }
done_dmg good
echo "ok shipped: $ok_digest"
echo "ok packaging checks: $passed damaged builds caught, intact ones pass (DMGs mounted: $can_mount)"
