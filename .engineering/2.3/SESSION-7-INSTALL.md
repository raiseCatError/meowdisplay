# Owner QA installation, 8 December 2026

Source: `codex/23-session7-qa` at `3576db03b354223ca8a93585512c3e2992dc738d`, built in worktree
`23-owner-qa-3576db03`. Output: `/Volumes/XcodeBuilds/DerivedData/meow-owner-qa-3576db03.WySFykk8`.
Version 2.3.0 (9000103), Debug, Xcode 27.1 (27A9275).

## State

| App | Build | Installed |
| --- | --- | --- |
| Mac sender | succeeded | yes, `~/Applications/MeowDisplay Dev.app`, launched and running |
| Mac receiver | interrupted at 16:16 | no |
| iPhone receiver | not started | no (phone still has 2.2.1 build 1, a developer install) |

The previous builder's script was interrupted during the receiver build. It had also been started
while `t7run --check` refused (T7Tmp 2.8 GiB free, floor 5 GiB). T7Tmp is full inside its disk image;
the physical T7 has 222 GiB free and XcodeBuilds 146 GiB. The remaining two builds wait for the owner.
Smallest proposed cleanup: `/Volumes/T7Tmp/ai-dev/caches/go-build` (4.1 GiB, rebuildable cache).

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
