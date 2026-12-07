# Android 2.0 compatibility evidence (AND-01)

Collected 2026-12-05 from the repository. No device was used.

## Released receiver

- Tag `v2.0.0` = 3a9bc815 (merge of #89, 2026-10-31). GitHub release "MeowDisplay 2.0.0" (2026-11-02).
  Google Play still serves 2.0.0 (release-221-checkpoint, 2026-12-03).
- Android is frozen for this mission (MISSION.md).

## Evidence that the current Mac sender still matches it

| Layer | Evidence | Strength |
| --- | --- | --- |
| Pairing v13, pin fingerprints, audio media frames | `fixtures/receiver-protocol/swift-vectors.json` is produced by `MacTests/CrossPlatformFixtureTests.swift` and replayed by Android core tests (`core/.../Fixtures.kt`). `git diff v2.0.0 origin/dev -- fixtures` is empty (13 files), and the Mac tests pass on dev | Strong: the Swift side must still reproduce the exact vectors Android 2.0 was tested against |
| Control chunking | `fixtures/receiver-protocol/control-chunks.json`, used by `MacTests/ControlChunksTests` and Android `ControlChunksTest` | Strong (unchanged since v2.0.0) |
| Remote endpoints, knock frame, tailnet filter, gestures, Stage Peek, viewport, workspace | `fixtures/remote/*`, `fixtures/gestures`, `fixtures/stage-peek`, `fixtures/viewport`, `fixtures/workspace`, unchanged since v2.0.0 | Strong at the vector level |
| Control-message capabilities (welcome features, optional messages) | docs/COMPATIBILITY.md and PROTOCOL.md: additive messages are sent only when the peer declares them. Session 2 (#368, 06e42b4d): `mac-to-android-2.0.json` records what a real `MacSender` sends Android 2.0's exact hello through a session; `MacToAndroid20Test.kt` parses and replays it in the v2.0.0 core | **Strong for the recorded steps** (hello, admission, ping, input request/grant/revoke, lock/unlock, video off/on, audio off/on, max FPS) once #368 merges; window workspace, clipboard and files are not sent to 2.0 (see session 3) |

## Gap and check (AND-02: PR #368, verified in CI by probe #367)

A CI guard that runs the released Android 2.0 core tests (from tag v2.0.0) against the current
`fixtures/`. It would run only when `fixtures/` changes, on ubuntu, in about 5 min. A vector change
that the released receiver can't accept would then fail. A larger step would record the Mac sender's
`welcome` and admitted-session control messages as fixtures and parse them with the v2.0.0 Kotlin
core. That needs a design first and touches the frozen Android code only as test input.

## Session 2: sender messages (2026-12-06, PR #368 head 208c1275 after review R-007)

- How it runs: a sender change that alters any recorded message fails `AndroidReceiverCompatibilityTests` on the
  `mac` job until the fixture is regenerated; a regenerated fixture differs from v2.0.0, so the `android` job
  extracts the v2.0.0 core, adds `MacToAndroid20Test.kt` and requires its result file to show at least one test,
  no skips, failures or errors. Android users never need to update: the test asserts the welcome's `min` is at
  most 2.0's protocol version (22) and that no `updateRequired` is sent.
- Verified: against the extracted v2.0.0 core (3a9bc815) on this Mac, 4 tests passed; mutations `allowed` as a
  string, `min` 23, and no `sessionInvite` each failed it. Full macOS suite on the branch: 4,669 tests, 0 failures.
- After R-007 (208c1275): the recording follows a first connection (hello before admission, the real
  invitation response), records Video Off, and the replay asserts each step's events; the types 2.0 ignores
  are an explicit list (`macDisplaySleep`, `macLockState`; the stream-settings messages it reads through
  `StreamSettingsWire` must parse there). Three more fixture mutations caught (Video Off removed, lock without
  input reset, unreadable profile).
- Verified in CI: run 47613744422, `android` job 145969427195: "Released Android receiver against these
  fixtures" saw the new fixture, ran the v2.0.0 core with `MacToAndroid20Test` (BUILD SUCCESSFUL in 1m 30s) and
  passed its fail-closed result check.
- Not verified: a physical Android device; window workspace, audio, clipboard and file messages.

## Session 3: audio, frame rate, the rest (2026-12-06, PR #368 head 9c0cfc4a)

- Added to the recording (a real `MacSender` against Android 2.0's hello): Audio Off and Audio On
  (`audioRequest`), and Max FPS 60 (`maxFPSRequest`). The v2.0.0 replay now checks the session's stream
  settings after each step: `AudioState` false then true, `MaxFPSPreference(enabled = true, maxFPS = 60)`.
  Verified locally: 2 Swift tests, the v2.0.0 replay 4/4; 2 Kotlin mutations caught (audio state left on, wrong
  frame rate). CI on 9c0cfc4a: `mac` and `android` pass.
- Streaming negotiation: the recorded welcome offers `tcp` and `quic` and protocol 23; 2.0 answers with its
  own `tcp`-only hello and protocol 22, and the session that follows is TCP (no QUIC message is recorded).
- Still not recorded (open): window workspace, clipboard and files. The welcome advertises them (`window`,
  `clipboard`, `files`, workspace features), but their messages start from requests the receiver sends, and
  the recorder only drives the sender's own steps. Recording them needs 2.0's request messages fed into the
  sender. Their payload vectors are the unchanged `fixtures/workspace` and `fixtures/remote` files.
- Not verified: a physical Android device.

## Session 4 (#368, 78b9f330)

Recorded and replayed in the released 2.0 core (tag v2.0.0):

- Remote Finder: Files switch off (`error: off`), the owner asked (`state: asking`), the owner declining
  (`state: denied`), a listing after that (`list`, `error: denied`). Read with 2.0's `RemoteFilesReply.parse`.
- Clipboard join with the Mac's clipboard sharing at its default (`state: off`). Every recorded clipboard
  state must be one of 2.0's `MacClipState` values (an unknown one reads as Off).
- The Mac's display list (`mirrorDisplayState`, sent on hello and admission, built asynchronously) in a final
  step of its own; 2.0's `StreamSettingsWire` reads it.

The recording no longer depends on Screen Recording permission (DEBUG-only `refuseCaptureForTesting()`).

Gaps (deliberately not recorded):

- A granted Remote Finder session: its state lists this Mac's folders. Needs a fake root set.
- Clipboard transfer (`event`, `read`, `data`, `readEnd`) and a granted clipboard: the hub asks the owner
  through a UI presenter. Needs a presenter seam.
- Window-mode workspace (catalog, thumbnails, icons, backdrop, window close): needs a running Window-mode
  engine with ScreenCaptureKit. Not host-testable as is.
- Transport negotiation beyond TCP: 2.0's hello offers `transports: ["tcp"]`, recorded; QUIC is not offered by
  2.0, so there is nothing to replay.

## Session 5 (2026-12-06): the four remaining gaps, and the seam each needs

#368 is unchanged (78b9f330). Under #363's workflow, in the integration candidate #378, it was green
(run 47682464003), including the `android` replay. None of the four gaps below was closed this session. Each one
needs a production seam that the brief does not allow adding only for a recording. They are listed here so
the next session can add each one with its own review:

| Gap | What 2.0 reads | Seam needed in the Mac sender | Risk if added |
| --- | --- | --- | --- |
| Granted Remote Finder | `state: granted` with the folder list, then `list` and `read` replies | inject the folder roots (today the real home folders) behind a protocol that a test can fill with a temporary tree | low: DEBUG-only injection, same pattern as `refuseCaptureForTesting()` |
| Clipboard transfer | `event`, `read`, `data`, `readEnd`, and a granted state | the clipboard hub asks the owner through a UI presenter; a test presenter that answers "allow" | medium: the consent path itself. The seam must not be able to grant in release builds (compile it out) |
| Window-mode workspace | catalog, thumbnails, icons, backdrop, window close | a capture engine protocol in place of ScreenCaptureKit, with a fake engine that serves fixed windows | high: Window mode's engine is large; this is a refactor, not a seam |
| QUIC with 2.0 | none: 2.0 offers `transports: ["tcp"]` only | none | nothing to replay |

Remote Finder and clipboard are the next two to do, each in its own PR with a review of the consent path.
No physical Android device was used.

## Session 6 (2026-12-07): granted Remote Finder and clipboard transfer recorded; Window Mode deferred

Corrections to the session 5 table:
- The granted Remote Finder state on the wire is `state: "ready"`, not `granted`.
- Clipboard needed **no** presenter. The owner's stored Always Allow policy (`ClipboardDevicePolicyStore`) is
  the real production grant path. The recording sets that policy in a private defaults suite and turns the
  hub on. No consent code path was added or bypassed.

| Gap | PR | Seam | Replayed in v2.0.0's core |
| --- | --- | --- | --- |
| Granted Remote Finder | #383 (6b33f78a, base dev) | DEBUG-only `MacSender.useRemoteFileRootsForTesting` (roots and home); consent goes through `FileBrowserService` as in production | roots, read-only grant, entries (kinds, sizes, dates), download mime type, ranged read reassembled with 2.0's digest; revoke, ask again, decline |
| Clipboard transfer | #384 (7b8f2877, stacked on #383) | none in product code: a `ClipboardHub` with its own pasteboard and defaults suite, wired as the app wires it | events parse and apply in order (`ClipboardSync`); inline text; a 28,000-byte range through `ClipBlobFetch` (range and whole digests); the Mac's read of Android's copy is one `ClipBlobWire.answer` serves; Android's copy lands on the Mac |
| Window-mode workspace | none | the capture-engine protocol (unchanged from session 5): `WindowWorkspaceEngine` and `WindowBrowserService` use ScreenCaptureKit and Accessibility directly | not recorded; only the welcome's `workspaceFeatures` and the layout vectors |

Evidence:
- Swift compare mode passed 3 runs out of 3 on each branch.
- Kotlin against v2.0.0, run locally the way CI's `android` job runs it: 5 tests, 0 failures. A mutant
  with a corrupted clipboard range digest fails it.
- Both fixtures were checked for paths, names and addresses from this Mac; none are present.

No Android device, emulator or simulator was used.
