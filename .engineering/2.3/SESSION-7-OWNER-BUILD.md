# Development builds for owner QA

Pinned source: `codex/23-session7-qa` at `3576db03b354223ca8a93585512c3e2992dc738d`. The framework-enabled CI job built Release Mac sender, Mac receiver and iOS device apps with app signing disabled. The run's artifact inventory contains only `ios-sim-products-1`. There is no verified installable owner-QA package from that run. The isolated IPA rehearsal used an ad-hoc fixture. The verified CI binaries used Release configuration. The owner’s A/B comparisons use development-signed Debug binaries under the same settings for both variants. Product latency or energy claims require subsequent representative Release measurements. A development-signed device app must be prepared for the owner's phone. [Build evidence](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849/job/146880107777)

At preparation time `t7run --check` refused with 2,966,552 KiB available on T7Tmp. Local generation, build, signing and installation were not performed. The procedure below is for the owner or a separately authorized build operator **after both storage checks pass**. It targets the existing development identities, leaves the public Mac app in place, and produces three .app bundles. It uses no release credentials, automatic provisioning changes, TestFlight, notarization or publishing jobs.

## 1. Establish the update target

| Product | Expected identity for this procedure | Owner check before installing |
| --- | --- | --- |
| Mac sender, Debug | `com.raisecaterror.meowdisplay.mac.debug`, team `CZ8BW9J896` | Existing `~/Applications/MeowDisplay Dev.app` uses this team/ID. `/Applications/MeowDisplay.app` is the separate Developer ID release identity `com.raisecaterror.meowdisplay.mac`. Leave it installed. |
| Mac receiver, Debug | `com.raisecaterror.meowdisplay.mac.receiver.debug`, same team | Record an existing Receiver Dev identity if present. A first installation has its own preferences and Keychain group. On one Mac plan a launch and framework availability check. |
| iPhone receiver | `com.raisecaterror.meowdisplay.ios`, same development team, matching application-identifier prefix and Keychain groups | Confirm the current install channel, version/build, and prior development signing record. iOS Debug uses the same bundle ID as the shipping app. Confirm the development profile covers this phone and the installed dev channel can accept the update. If the only install is the store build, or continuity cannot be established, hold the phone install for an owner decision. |

Privately record the current peer names/fingerprints available in the UI, saved input/clipboard/file policy, TCC grants, selected profiles and embedded/manual remote-access state. Keep existing app bundles and the prior known-good development build for rollback. Retain an appropriate existing owner-managed backup. Keychain identities and tailnet state are not portable fixtures. Do not copy private keys, clone node state, delete containers, uninstall to make an update fit, or use Forget Device/Reset. A new Debug identity cannot inherit a release identity's pairing by assumption. If only the release pair is trusted, keep that pair intact and obtain explicit owner consent for a separate Dev pairing. If existing embedded access is already enabled, settle the off-state plan with the owner before launch. The Mac apps may resolve the same per-user Tailnet state directory; run them separately for the launch checks.

## 2. Prepare the exact source on approved storage

From a normal terminal run `t7run --check` and `t7run --preflight xcode`. Both must succeed with the existing T7 volume checks and unmodified 8 GiB internal floor. Confirm sufficient working capacity on T7Tmp **and** XcodeBuilds for copies, packages and builds. Have Xcode 27.1, the existing Apple Development identity for the team and applicable development profiles available. No one has to connect a device to build for a generic destination.

Run the following blocks in **one** `t7run bash` shell. Quit on a guard failure. Choose two private shell values first: `QA_MARKETING_VERSION` for this development installation and `QA_BUILD_NUMBER`, a numeric local QA build later than the previous development build on the target. Record both in the QA log. Do not reserve a store number.

```bash
set -euo pipefail
: "${T7_RUN_DIR:?start inside t7run}" "${TMPDIR:?}"
: "${QA_MARKETING_VERSION:?set the development marketing version}"
: "${QA_BUILD_NUMBER:?set the numeric local development build}"
[[ "$QA_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]
export RUNNER_TEMP="$TMPDIR"
repo=/Users/jaisukka/Projects/MeowDisplay
seed=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-mission
sha=3576db03b354223ca8a93585512c3e2992dc738d
src=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-owner-qa-3576db03
test ! -e "$src"
git -C "$seed" fetch origin refs/heads/codex/23-session7-qa
test "$(git -C "$seed" rev-parse FETCH_HEAD)" = "$sha"
git -C "$seed" worktree add --detach "$src" "$sha"
cd "$src"
test "$(git rev-parse HEAD)" = "$sha"
out=$(mktemp -d /Volumes/XcodeBuilds/DerivedData/meow-owner-qa-3576db03.XXXXXXXX)
printf 'Owner build output: %s\n' "$out"
xcodebuild -version | rg -x 'Xcode 27\.1'
```

On a resumed build, use the previously recorded clean candidate worktree at the exact SHA and the recorded output path. Leave existing worktrees in place. The active press-kit checkout supplies only the local generation helper. Start the local project spec from the **candidate's** tracked `project.yml`, which has the three embed phases and the Dev IDs. Compare any additional required signing overrides locally. Do not copy the older main checkout's project.local.yml or .env into the candidate. The helper accepts the exported team. The pinned installer verifies XcodeGen 2.49.0 before use.

```bash
git check-ignore -v project.local.yml
test ! -e project.local.yml
test ! -e generate-local.sh
test ! -e .env
cp project.yml project.local.yml
cp "$repo/generate-local.sh" ./generate-local.sh
export DEVELOPMENT_TEAM=CZ8BW9J896
generator=$(scripts/ci/install-xcodegen.sh)
export PATH="$(dirname "$generator"):$PATH"
./generate-local.sh
```

## 3. Stage and verify the real framework

A possible local input exists at `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-tailscale/build/tailscale`. Its presence alone establishes neither provenance nor installability. Use the candidate verifier on that directory inside the guarded shell. If it passes and the source is the recorded pinned build, copy **only** the xcframework and its manifest. Otherwise build once in this new worktree using the pinned recipe. The simulator slice is required for the verifier's three-slice inventory; compiling it does not boot a simulator.

```bash
cache=/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-tailscale/build/tailscale
fw="$src/build/tailscale"
mkdir -p "$fw"
# Cached-input path; stop here on a failed verification.
scripts/tailscale/verify-framework.sh "$cache"
ditto "$cache/MeowTailnet.xcframework" "$fw/MeowTailnet.xcframework"
cp "$cache/BUILD-INFO.txt" "$fw/"
```

For a fresh build **in place of the cached-input block**, run `scripts/tailscale/build-libtailscale.sh "$fw" macos ios ios-sim xcframework` with `fw="$src/build/tailscale"`. Keep a separate verified reference before Xcode runs. Save its manifest digest with the candidate SHA.

```bash
reference="$out/reference"
mkdir "$reference"
ditto "$fw/MeowTailnet.xcframework" "$reference/MeowTailnet.xcframework"
cp "$fw/BUILD-INFO.txt" "$reference/"
scripts/tailscale/verify-framework.sh "$reference"
shasum -a 256 "$reference/BUILD-INFO.txt"
```

## 4. Build and verify the three installable apps

Use the owner's existing development signing identity/profile. Specifying a physical-device SDK destination below produces an iPhone .app without selecting, installing on or launching a device. If Xcode requests a new device registration, signing asset or provisioning change, stop and identify the missing prerequisite.

```bash
build_app() {
  local scheme="$1" dest="$2" dd="$3"
  shift 3
  xcodebuild build -project MeowDisplay.xcodeproj -scheme "$scheme" \
    -configuration Debug -destination "$dest" -derivedDataPath "$out/$dd" \
    -clonedSourcePackagesDirPath "$out/packages" \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic \
    CODE_SIGN_IDENTITY="Apple Development" CODE_SIGNING_ALLOWED=YES \
    MARKETING_VERSION="$QA_MARKETING_VERSION" CURRENT_PROJECT_VERSION="$QA_BUILD_NUMBER" \
    MEOW_REQUIRE_TAILNET=YES "$@"
}
build_app OpenSidecarMac 'generic/platform=macOS' sender ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO
build_app OpenSidecarMacReceiver 'generic/platform=macOS' receiver ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO
build_app OpenSidecariOS 'generic/platform=iOS' iphone
sender="$out/sender/Build/Products/Debug/MeowDisplay Dev.app"
receiver="$out/receiver/Build/Products/Debug/MeowDisplay Receiver Dev.app"
phone_apps=("$out"/iphone/Build/Products/Debug-iphoneos/*.app)
test "${#phone_apps[@]}" -eq 1
phone="${phone_apps[0]}"
for app in "$sender" "$receiver"; do
  MEOW_TAILNET_PLATFORM=macos MEOW_TAILNET_REQUIRE_SIGNED=YES \
    scripts/tailscale/verify-app-bundle.sh present "$app" "$reference"
done
MEOW_TAILNET_PLATFORM=iphoneos MEOW_TAILNET_REQUIRE_SIGNED=YES \
  scripts/tailscale/verify-app-bundle.sh present "$phone" "$reference"
for app in "$sender" "$receiver" "$phone"; do
  codesign --verify --deep --strict "$app"
  codesign -dv --verbose=4 "$app" 2>&1 | rg '^(Identifier|TeamIdentifier|Authority)='
done
test -s "$phone/embedded.mobileprovision"
```

Require the exact three IDs in the table, Apple Development signing and the expected TeamIdentifier on each. Compare the Mac Dev apps' designated requirements (`codesign -dr -`) and signed Keychain entitlements with the prior installs. Inspect the phone app's signed entitlements (`codesign -d --entitlements :-`) and its embedded profile locally (`security cms -D -i`). Check expiration, the owner's phone in ProvisionedDevices, development signing, application-identifier prefix, bundle ID and allowed Keychain groups. Keep profile bytes and device identifiers out of reports. The framework verifier compares the platform slice, privacy manifest, notices, nested signature and Mac hardened-runtime flags to the independent reference. Retain the three signed bundles and reference under the recorded external output path.

**Owner install gate.** After the owner approves the exact build and destinations, quit the previous Dev app, preserve its bundle and update the Dev app at its existing user Applications path. Install the receiver-only Dev app separately. On iPhone use Xcode's Devices and Simulators → the physical iPhone → Installed Apps → add the verified device .app over the compatible existing development installation. Stop on a proposed uninstall, signing mismatch, unexpected peer fingerprint, or missing usual pairing/grants. For a regression, quit the QA app, preserve the redacted evidence, and return to the prior compatible Dev bundle in place where supported. If reverting the phone build would require deletion or could downgrade its data schema, leave it in place pending owner direction. Restore any reversible test settings. First launch and testing follow the [two-device run card](SESSION-7-QA.md#minimum-two-device-run-card).
