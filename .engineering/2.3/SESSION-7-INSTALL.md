# Owner QA installation, 8 December 2026

Source: `codex/23-session7-qa` at `3576db03b354223ca8a93585512c3e2992dc738d`, built in worktree
`23-owner-qa-3576db03`. Output: `/Volumes/XcodeBuilds/DerivedData/meow-owner-qa-3576db03.WySFykk8`.
Version 2.3.0 (9000103), Debug, Xcode 27.1 (27A9275).

## State

| App | Installed (2.3.0, 9000103) | Launch check |
| --- | --- | --- |
| Mac sender | `~/Applications/MeowDisplay Dev.app` | running |
| Mac receiver | `~/Applications/MeowDisplay Receiver Dev.app` (first install) | launched, then quit |
| iPhone receiver | iPhone 14 Pro Max, in place over 2.2.1 (1) | not verified, phone was locked |

The previous builder's script was interrupted during the receiver build. With owner approval,
`/Volumes/T7Tmp/ai-dev/caches/go-build` was deleted (T7Tmp 2.8 to 6.9 GiB free), then both remaining
builds ran through `t7run`. Receiver and iPhone apps are signed by team `CZ8BW9J896` with Apple
Development; the iPhone profile includes the phone and expires 2027-09-29. Their framework slices show
the same one-byte difference described below. A copy of the phone app's `Library` from before the
update is in `rollback/phone-data-2.2.1`; there is no copy of the 2.2.1 phone binary.

## Sender verification

- Identifier `com.raisecaterror.meowdisplay.mac.debug`, team `CZ8BW9J896`, Apple Development.
  Designated requirement and Keychain group match the previous Dev build (9000102).
- Universal (arm64, x86_64). `codesign --verify --deep --strict` passes.
- Framework: pins check passed. `BUILD-INFO.txt` SHA-256
  `3516ff4d972ec4fadb0214ec6e3a444112774044eeba74a0ff3649c9a6d473b5`.
- `/Applications/MeowDisplay.app` (2.1.0) untouched.
- Rollback: `rollback/previous-9000102.app` (and `rollback/MeowDisplay Dev.app`) under the output path.

## Finding: verify-app-bundle.sh fails on team-signed Mac builds

It reports "the embedded binary is not the verified slice". After removing signatures, each
architecture differs in one byte: `__LINKEDIT` vmsize, left larger by the Apple Development signature.
The script's other checks were run by hand and pass. Release signing is likely affected the same way
(not tested). Fix before #382 is relied on for a signed release.
