# MeowDisplay 2.3 mission: session 2 report (2026-12-06)

Session 1's report (FINAL-REPORT.md) stays as written. This file covers session 2 only. Nothing is merged; every
branch is on origin; all PRs are drafts into dev.

## 0. Session 1, reconciled

Session 1 did not reach its targets, and its report says so: `mac` went from 16 to 10–13 min (not the 60 % cut),
the comprehensive Duo verdict from 47 to 36–38 min (not 15–25), no streaming code was optimized, Tailscale was
research and an ADR only, the Android guard covered test vectors but not the messages the Mac sends, and four
draft PRs (#363, #364, #365, #368) were left for the owner. Session 2 started from there.

## 1. Status by work item

Legend: **Implemented** (code on a branch), **Verified** (by the named check), **Partial**, **Inferred** (reasoned,
not measured), **Blocked** (needs the owner or hardware).

| Item | State | Evidence |
| --- | --- | --- |
| Duo test audit: every one of the 33 CI UI tests mapped to behavior, platform need and host coverage | Implemented, verified by reading | DUO-TEST-AUDIT.md |
| Duo tiers: host on every PR, 7-test platform suite on dev pushes, complete suite for promotion and unsure cases (D-011) | Implemented (#363), verified | 185 CI-script tests; run 10 green; promotion gate rejects `platform-suite` (tested) |
| First touch never normalized by retries: touch probe (surface + window counts), received-touch failures fail at once (D-011, replaces D-010) | Implemented (#371 + #363), verified | runs 10 and 11 green with 0 wake retries; run 11 is the first with the window counter |
| Auto-hide countdown extracted as a host-tested value type that production drives | Implemented (#371), verified | ControlAutoHideCountdownTests incl. 300-seed model check; mutations caught |
| Calculator O(n²) → linear, canonical equivalence kept, regression benchmark | Implemented (#371), verified | 4,000 lines 6.68 → 1.24 s; ratio test; 2,000-sheet equivalence; mutation caught |
| D-013: keep the Mac app build in `mac-tests` | Decided by measurement | separating it saved 1.2 min but grew apple-builds 3–4 min |
| Routine PR ≈ 5–10 min | **Partial** | a routine PR into dev runs host checks only: `mac` 12.5 min (mac-tests 7.7, apple-builds 12.2 is the floor). Not met |
| Comprehensive ≈ 15–25 min | **Not met** | runs 10 and 11: 41.7 and 34.3 min (boot + the 15-min settle D-009 + a 14–19 min shard). Now only on promotion, CI changes and unsure runs |
| Focused local check ≈ 1–3 min | Implemented | `-only-testing:` a class runs in about 1 min incremental (e.g. TailnetRelayTests 10 tests + build ≈ 70 s) |
| Android 2.0: what today's Mac sends, replayed in the released v2.0.0 core | Implemented (#368), verified locally and in CI (run 47613744422, `android` job: replay ran on v2.0.0 and passed) | first-connection recording, per-step replay; 4 Kotlin tests pass against v2.0.0; 6 fixture mutations caught (3 before R-007, 3 after) |
| Streaming host benchmark + optimization | Implemented (perf/23-streaming-bench), verified | Annex-B split 6.8–8.3× faster (PERFORMANCE.md lead 3), equivalence on 3,000 random frames, mutation caught |
| Embedded Tailscale: pinned dependency build | Implemented, verified | three slices link; BUILD-INFO pins; measured size/memory/startup (TAILSCALE.md) |
| Embedded Tailscale: native boundary, adapter, lifecycle, secure state, interactive login, transport interop, reconnect, logout | Implemented (feature/23-embedded-tailscale), verified against a local test control server | `scripts/tailscale/interop.sh`: all checks pass after the R-007 fixes; two libtailscale bugs (R-007 A2, A7) block shipping (ADR-002) |
| Embedded Tailscale: discovery, coexistence with the manual route, app wiring, observed-source wiring | **Not started** | ADR-002 §7 lists what linking needs |
| Embedded Tailscale on a real tailnet / devices | **Blocked** | needs the owner's account and devices (not authorized) |
| Codex reviews at risk boundaries | Done twice | R-006 (round 1, 6 findings: 4 fixed, 1 accepted, 1 rejected); R-007 (round 2, 15 findings: 12 fixed, 1 partly, 2 upstream libtailscale bugs open and blocking shipment) |

## 2. CI

| Run | Head | `mac` | `ios-duo` | Notes |
| --- | --- | ---: | ---: | --- |
| baseline medians | | 16.0 | 47.0 | |
| session 1 runs 7–9 | | 11.5–13.0 | 35.6–37.9 | 15-min settle |
| 10: 47607833724 | 02dc8fc4 | 12.5 | 41.7 | tiers + probe; 0 wake retries; shard 1 boot 6.3 min |
| 11: 47611626320 | 23e34f9a | 12.7 | 34.3 | window counter, `full` output, attribute parsing; 0 wake retries |

Required-check semantics are unchanged: `mac`, `conventional`, `release-tooling` and `android` on dev; the promotion
gate on main and release/* still requires the complete Duo suite on the tested products, and now refuses a
platform-suite pass by its class list. Every unsure case falls to the complete suite. No ruleset was changed.

Where the remaining time goes: on the comprehensive tier, the D-009 settle (15 min after boot) plus the larger
shard (16–19 min). On a routine PR, `apple-builds` (about 12 min: iOS device build, the Mac receiver, the SDK
gate) is the `mac` floor, not the tests. Neither can drop much further on hosted runners without the options
the brief excludes (Xcode Cloud, more runners, a self-hosted Mac).

## 3. Embedded Tailscale (P2)

Done through the interop step on a local test control plane; details in ADR-002 and TAILSCALE.md.

- Size: about 18.4 MB (macOS) and 17.6 MB (iOS) per arm64 binary; memory about 17 MB per running node (two
  nodes: 40 MB process RSS); warm start under 10 ms, first start 1–2.6 s (page-in); build about 2.5 min for
  three platforms from an empty cache, no CI impact today.
- Interop: login (URL from status, never printed), Running with 100.x addresses, a connection through both
  bridges into an ordinary `NWListener`, the receiver's bridge naming the Mac's tailnet address as the peer,
  32 MiB at 37 MiB/s each way, reconnect from saved state without a login (≈0.3 s), logout deleting the state.
- Trust model unchanged by construction: the bridge carries TLS ciphertext between the node and the existing
  listeners; pinning, pairing and input grants stay where they are; 127.0.0.1 is never treated as a peer.

**Privacy disclosure.** Before the logtail omission was added, five short probe runs (2026-12-06, about
04:20–04:35Z) used a default tsnet build, which uploads startup logs to `log.tailscale.com`: most likely a
random log ID, the hostname "meowdisplay-probe", OS/build details and failed connections to 127.0.0.1:9. No
account, key, credential or user data existed to send. Every later build carries `ts_omit_logtail`. A second
leak path was found and fixed: tsnet prints the login URL to stderr every 5 s through Go's standard logger; the
build overlay silences it, and the interop check fails if the URL reaches the output (it did before the fix).

## 4. Branches and PRs (none merged)

| Branch | Head | PR | Content |
| --- | --- | --- | --- |
| `ci/23-validation-redesign` | 23e34f9a | #363 | CI redesign + tiers + probe wiring; merges #371 |
| `test/23-host-behavior` | 43edac96 | #371 | countdown, touch probe (surface + window), calculator index |
| `ci/23-android-20-fixture-guard` | 208c1275 | #368 | released 2.0 core vs fixtures and today's sender messages |
| `test/23-fast-reconnect-tests` | 5ddcaa0f | #364 | (session 1) fast reconnect tests |
| `fix/23-capture-recovery-test` | 81e28cef | #365 | (session 1) capture ownership sequence test |
| `perf/23-streaming-bench` | 39eb325f (pushed) | none yet | Annex-B split + benchmark |
| `feature/23-embedded-tailscale` | a30417af | none | build, boundary, bridge, adapter, interop (not linked into apps) |
| `mission/2.3` | this | none | records |

Suggested merge order (owner): #371 → #363 (contains #371) → #364 → #365 → #368 → perf. #368 touches
`Mac/MacSender.swift` (an extraction); the others do not overlap. All merge cleanly into the CI head (checked in
session 2). `project.local.yml` in the owner's checkout needs the two new MacTests sources from the perf and
Tailscale branches when those merge.

## 5. Owner decisions

1. Merge the PRs above (no auto-merge). After #363: confirm the rulesets still read `mac` and `ios-duo`.
2. R-006 #3: should a platform pass on dev be allowed to close the integration issue a complete-suite failure
   opened (current: yes)?
3. Accept the comprehensive Duo time (≈36–42 min, promotion only), or revisit D-009's settle.
4. Embedded Tailscale: ship it (link the adapter behind an off-by-default setting) or keep it on its branch;
   accept ≈18 MB per architecture; decide the x86_64 Mac slice; name a tailnet and account for a manual check.
5. Open a PR for `perf/23-streaming-bench` (its CI will run the full Duo under dev's current workflow).

## 6. Limits and what was not verified

- No simulator or device was used locally. Duo behavior is verified only by hosted CI runs.
- Streaming numbers are host micro-benchmarks on Apple silicon, not device or end-to-end measurements (#123).
- Tailscale was never run against Tailscale's real control plane, DERP or across two machines.
- The internal disk is at about 8 GiB free, the level where t7run starts refusing Xcode builds.
