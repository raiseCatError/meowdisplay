# Archive

Historical documents kept for the record. Nothing listed here is maintained
or authoritative: each file starts with a note naming the document to use
instead.

A document is moved here only when it describes a finished release, a newer
document covers its subject, and no code, tooling, test or active
instruction depends on it at its old path. Moved files keep their history:
use `git log --follow`.

## 1.20.0 launch — [`1.20/`](1.20/)

Material for the first public release (October 25, 2026), superseded by
2.0.0 and 2.1.0.

| File | Was | What it records | Use instead |
| --- | --- | --- | --- |
| [RELEASE_ASSETS.md](1.20/RELEASE_ASSETS.md) | `RELEASE_ASSETS.md` | 1.20.0 screenshot and asset plan | [fastlane/APP_STORE_LISTING.md](../../fastlane/APP_STORE_LISTING.md), [tools/press-kit/README.md](../../tools/press-kit/README.md) |
| [APP_STORE_LAUNCH.md](1.20/APP_STORE_LAUNCH.md) | `launch/` | 1.20.0 launch announcement | [README.md](../../README.md), [CHANGELOG.md](../../CHANGELOG.md) |
| [SOCIAL_POSTS.md](1.20/SOCIAL_POSTS.md) | `launch/` | Unposted 1.20.0 social drafts | [README.md](../../README.md), [CHANGELOG.md](../../CHANGELOG.md) |

## 2.0 handoffs — [`2.0/`](2.0/)

Written at the end of local 2.0 development (2026-10-31) and moved here from the
repository root and `handoff-2.0/`. A few source comments still cite
`handoff-2.0/COMPLETION-MATRIX.md`, which is now
[2.0/COMPLETION-MATRIX.md](2.0/COMPLETION-MATRIX.md).

| File | What it records | Use instead |
| --- | --- | --- |
| [CLOUD-HANDOFF-2.0.md](2.0/CLOUD-HANDOFF-2.0.md) | Local-to-cloud handoff: state, QA done, release pipeline as found | [BRANCHING.md](../development/BRANCHING.md), [RELEASE.md](../release/RELEASE.md), [ARCHITECTURE.md](../architecture/ARCHITECTURE.md) |
| [COMPLETION-MATRIX.md](2.0/COMPLETION-MATRIX.md) | 2.x requirement status, 2026-10-28 … 31 | [PARITY.md](../PARITY.md), [CHANGELOG.md](../../CHANGELOG.md) |
| [BRANDING-AUDIT.md](2.0/BRANDING-AUDIT.md) | Where legacy OpenSidecar/OpenDisplay names remain, and why | [TERMINOLOGY.md](../development/TERMINOLOGY.md) |
| [EXTEND-START-ALTTAB-FINDINGS.md](2.0/EXTEND-START-ALTTAB-FINDINGS.md) | Extend start latency caused by AltTab flooding replayd | [ARCHITECTURE.md](../architecture/ARCHITECTURE.md), `Mac/ShareableContentBroker.swift` |
| [PRIVACY-SHIELD-CRASH-SAFE-DESIGN.md](2.0/PRIVACY-SHIELD-CRASH-SAFE-DESIGN.md) | Design note behind the crash-safe shield prototype | [SECURITY.md](../../SECURITY.md), [Prototypes/CrashSafeShield/ASSESSMENT.md](../../Prototypes/CrashSafeShield/ASSESSMENT.md) |
| [RELEASE-2.0.0-ANDROID-QA-WAIVER.md](2.0/RELEASE-2.0.0-ANDROID-QA-WAIVER.md) | Owner's Android QA waiver for 2.0.0 only | [RELEASE.md](../release/RELEASE.md) |
| [STORE-ACCESSIBILITY.md](2.0/STORE-ACCESSIBILITY.md) | What was verified for the 2.0 store accessibility declarations | No maintained replacement; check the store consoles before submitting |

## Later campaign records

| Records | What they are | Use instead |
| --- | --- | --- |
| [2.2/2.2-qa-checklist.md](2.2/2.2-qa-checklist.md) | The 2.2 owner QA rounds (was `docs/qa/`). Unchecked items are not evidence that anything passed; outstanding Thunderbolt and closed-lid checks are tracked in issues [#291](https://github.com/raiseCatError/meowdisplay/issues/291) and [#255](https://github.com/raiseCatError/meowdisplay/issues/255) | [2.2.0 release notes](../release/2.2.0-notes.md) |
| [ci/](ci/) | The November 2026 CI speed campaign and its evidence (was `docs/ci/`) | [BRANCHING.md](../development/BRANCHING.md) |
| [ux-review/](ux-review/) | iOS control-surface review notes and before/after captures (was `ux-review/`). `Shared/RemoteViewport.swift` still cites the old path | [RECEIVER_CONTROLS.md](../features/RECEIVER_CONTROLS.md) |

## Current documentation

Start at the [README](../../README.md#documentation), then
[ARCHITECTURE.md](../architecture/ARCHITECTURE.md), [SETUP.md](../SETUP.md),
[CONTRIBUTING.md](../../CONTRIBUTING.md) and [RELEASE.md](../release/RELEASE.md).
