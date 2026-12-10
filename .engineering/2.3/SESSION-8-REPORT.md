# Session 8 report (10 December)

## Branches (pushed to origin; draft PRs #388 latency, #389 header, #390 address, #391 account, #392 verifier; nothing merged)

| Problem | Branch | Head | Base |
| --- | --- | --- | --- |
| P1 remote video delay | `fix/23-video-delivery-window` | `c0fd4f9b` | `dev` 710451ec |
| P2 pane menu bar off its tab row | `fix/23-pane-header-row` | `311476ff` | `dev` 710451ec |
| P3 address list, resend on change; P4 setup copy | `fix/23-remote-address-picker` | `a7fa95d5` | `feature/23-embedded-tailscale` 26ed0150 (#375) |
| P4 masked account, sign-out copy | `feat/23-tailscale-account` | `16612665` | `feature/23-embedded-tailscale` 26ed0150 (#375) |
| P5 verifier `__LINKEDIT` | `fix/23-verifier-linkedit` | `a4501d06` | `feature/23-tailscale-release-integrity` 6f6f8c64 (#382) |
| QA candidate | `codex/23-session8-qa` | `a68490bb` | `3576db03` + all of the above except P5 |

Worktrees: `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-s8-{latency,header,address,account,verifier,qa}`.

## Tests

- Local `xcodebuild test` (Xcode 27.1, serial, OpenSidecarMacTests): the latency, diagnostics, perf-lab, remote-endpoint and guidance classes all pass (see SESSION-8-LATENCY.md). On the merged QA tree, IntegratedTailnet, RemoteEndpointsWire, RemoteAccessGuidance, VideoDeliveryWindow, MacSenderPipelineState and AdaptiveSenderCallSite all pass.
- `tools/perf-lab/test_perf_lab.py`: 44 tests pass.
- `scripts/tailscale/test-packaging-checks.sh`: 37 damaged builds caught; intact ones pass (P5 cases included).
- Not run here: the pane-header UI test (`AdaptiveLayoutTests`) needs hosted CI (no local simulators), and there is no CI for any branch yet.

## Reviews

- Codex reviewed P1: seven findings, all fixed (SESSION-8-LATENCY.md).
- Codex hit its usage limit before reporting on P3 and P5, and P4 was never sent to it. P3, P4 and P5 are self-reviewed only. Codex is available again on 12 December.

## Findings without code changes

- **Privacy Shield cursor.** macOS draws the pointer on its own hardware layer, above shielding-level windows. The public hide calls (`CGDisplayHideCursor`, `NSCursor.hide`) work only while the app is frontmost. Hiding it in the background needs a private API, which is out. Recommendation: say so in Privacy Shield's "what it can't do" text. Not changed.
- **Availability states.** Remote Access shows what is known (paired, last shared, source) and claims no reachability until a connection tries. No probing was added.
- Multi-account: SESSION-8-MULTI-ACCOUNT.md. Biometric unlock: SESSION-8-REMOTE-UNLOCK.md (design only).

## QA build 9000111

Source `a68490bb481ef24486eae52221a1760313667ae6`. Debug, Xcode 27.1, Apple Development (team
CZ8BW9J896), `MEOW_REQUIRE_TAILNET=YES`. Framework `BUILD-INFO.txt` SHA-256 `3516ff4d…a473b5`
(unchanged from 9000103). Copies: `/Volumes/XcodeBuilds/QA/9000111/`.

| App | Bundle ID | Version | Main executable SHA-256 (first 16) |
| --- | --- | --- | --- |
| MeowDisplay Dev.app | com.raisecaterror.meowdisplay.mac.debug | 2.3.0 (9000111) | `59ae5a1f7e89193a` |
| MeowDisplay Receiver Dev.app | com.raisecaterror.meowdisplay.mac.receiver.debug | 2.3.0 (9000111) | `beddc6414915a6ef` |
| OpenSidecariOS.app | com.raisecaterror.meowdisplay.ios | 2.3.0 (9000111) | `30b28ed73d013b74` |

All three pass `codesign --verify --deep --strict`. On these bundles, the old `verify-app-bundle.sh` fails
all three ("not the verified slice"); the fixed one passes all three with `MEOW_TAILNET_REQUIRE_SIGNED=YES`.
Not installed anywhere.

## Installation (owner approved, 10 December)

Found before installing: Mac sender and receiver Dev apps both 2.3.0 (9000103), team CZ8BW9J896; no
9000110 anywhere on this Mac; `/Applications/MeowDisplay.app` 2.1.0 untouched. iPhone: `devicectl`
first listed it unavailable; once it was on Wi-Fi it read 2.3.0 (9000103). No 9000110 on either device.

Rollback: `/Volumes/XcodeBuilds/QA/rollback-9000103/` (sender, receiver and iPhone app from
`3576db03`; all pass `codesign --verify --deep --strict`). Older rollbacks kept as they were
(`meow-owner-qa-3576db03.*/rollback/`: 9000102 sender, 2.2.1 phone data). iPhone app data before the
update: `rollback-9000103/phone-data-9000103/Library` (5.2 MB, `devicectl` copy; no Documents folder).

| Device | Installed | Source | Check |
| --- | --- | --- | --- |
| Mac sender `~/Applications/MeowDisplay Dev.app` | 2.3.0 (9000111), running | `a68490bb` | executable `59ae5a1f7e89193a` = QA copy; designated requirement and entitlements identical to 9000103 (keychain, pairings and TCC permissions carry over) |
| Mac receiver `~/Applications/MeowDisplay Receiver Dev.app` | 2.3.0 (9000111), not running (as before) | `a68490bb` | executable `beddc6414915a6ef` = QA copy; requirement and entitlements identical |
| iPhone 14 Pro Max (Wi-Fi) | 2.3.0 (9000111), installed in place, not launched | `a68490bb` | `devicectl` reports 9000111; app ID `CZ8BW9J896.com.raisecaterror.meowdisplay.ios` unchanged (keychain kept); profile includes the phone, expires 2027-09-29 |

The apps carry no commit of their own: the SHA rests on the QA copies' `SOURCE-SHA` and the matching
executable hashes.

## CI (draft PRs, read 10 December)

| PR | Passed | Pending | Skipped |
| --- | --- | --- | --- |
| #388 latency | changes, conventional, android, release-tooling, press-kit | mac-tests, apple-builds, duo-tests (1, 2) | |
| #389 header | changes, conventional, android, release-tooling | mac-tests, apple-builds, duo-tests (1, 2) | press-kit |
| #390 address | changes, conventional, android, release-tooling | mac-tests, apple-builds | tailnet-apps, duo-tests, press-kit |
| #391 account | changes, conventional, android, release-tooling | mac-tests, apple-builds | tailnet-apps, duo-tests, press-kit |
| #392 verifier | changes, conventional, mac, release-tooling | tailnet-apps | mac-tests, apple-builds, ios-duo, duo-tests, android, press-kit |

No failures so far. Second read (about 40 minutes after the push): the macOS jobs (mac-tests,
apple-builds, duo-tests, tailnet-apps) are mostly still queued for runners; only #389's Tests run had
started. Read again before relying on any PR.

## Owner QA procedure (needs approval to install)

1. **Install, keeping rollback.**
   - Mac: back up the current `~/Applications/MeowDisplay Dev.app` and `MeowDisplay Receiver Dev.app` (9000103), then replace them with the 9000111 copies.
   - iPhone: install `OpenSidecariOS.app` over 9000103 (same bundle ID, team CZ8BW9J896).
   - Pairing, settings and Tailscale state live outside the bundles and stay.
2. **Latency A/B on the same link as the recording.**
   - Jio LTE iPhone, Mac on its normal network, Built-In Tailscale on both.
   - Two panes (Full Desktop + Firefox), Performance profile.
   - Open the Stream Info HUD. Move a window continuously for 60 s with each Priority (Latency, Balanced, Smoothness).
   - Expect: frame age settles below ~0.5 s and does not grow. Input and video stay together. Frame rate may drop on a narrow link; delay must not grow.
   - Repeat once with the external Tailscale app path for comparison.
3. **Address list.**
   - Connect once, then turn Built-In Tailscale on (or off) on the Mac mid-session.
   - Within ~10 s, iPhone Settings › Remote Access lists the Mac's built-in address marked "Mac's built-in Tailscale". The saved address is unchanged until you tap one and Save.
4. **Account.** Built-In Tailscale settings show a masked account; Show Account reveals it, Hide masks it. Don't sign out unless you intend to: it needs a new sign-in.
5. **Pane header.** iPhone portrait and landscape, a Terminal pane: the "Terminal ‹" menu sits on the tab row; with a narrow pane it folds to the chevron on the same row.
6. **Rollback.** Reinstall the 9000103 backups (Mac) and the 9000103 iPhone build if anything regresses.

## Approvals needed

- Installing 9000111 on the Mac and iPhone.
- Reviewing and merging draft PRs #388–#392 (CI runs on push; not yet read).
- The libtailscale send-buffer cap, if wanted later; not done.
