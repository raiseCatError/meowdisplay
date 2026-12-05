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
| Control-message capabilities (welcome features, optional messages) | docs/COMPATIBILITY.md and PROTOCOL.md: additive messages are sent only when the peer declares them | **Medium**: no test replays the released Android 2.0 parser against today's Mac messages |

## Gap and check (AND-02: PR #368, verified in CI by probe #367)

A CI guard that runs the released Android 2.0 core tests (from tag v2.0.0) against the current
`fixtures/`. It would run only when `fixtures/` changes, on ubuntu, in about 5 min. A vector change
that the released receiver can't accept would then fail. A larger step would record the Mac sender's
`welcome` and admitted-session control messages as fixtures and parse them with the v2.0.0 Kotlin
core. That needs a design first and touches the frozen Android code only as test input.
