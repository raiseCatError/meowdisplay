# MeowDisplay 2.3 mission: session 3 report (2026-12-06)

FINAL-REPORT.md (session 1) and SESSION-2-REPORT.md stay as written. This file covers session 3 only; its working
log is SESSION-3-LOG.md. Nothing is merged. Every branch is on origin, and every PR is a draft into dev.
origin/dev (83d3b467) and origin/main (a4e9f38d) did not move during the session.

## 1. Status by work item

Legend: **Implemented** (code on a branch), **Verified** (by the named check), **Partial**, **Blocked** (needs the
owner, an account or hardware, none of which this session may use).

| Item | State | Evidence |
| --- | --- | --- |
| #370: Mac 2.2.0 crash at launch on macOS 27.2.1 | Implemented (#372), verified on a host harness and CI green | `pmset` read on the main thread spun the run loop during SwiftUI scene construction; `RunLoopFreeSubprocess`. Harness: production wait ran queued main-run-loop work 0/3 times, the old wait 3/3. Not reproduced on 27.2.x (inferred from the stack) |
| Integration of #371, #363, #364, #365, #368, #373, #372 | Verified | All merge cleanly onto dev in that order; draft #374 (DO NOT MERGE) runs CI on the combination: all green except its intended `conventional` failure (title). #374 predates #375 and #368's 9c0cfc4a |
| CI semantics: fail-closed, a skip is not a pass | Implemented (#363 4382419e), verified | A complete-suite failure clears only on a complete pass. Only the 5 listed `ALLOWED_SKIPS` may skip, each with a notice. 196 CI-script tests, 2 mutations caught. Duo on #363 and #374: green, exactly those 5 skips, no touch-probe retries |
| Routine PR tier, measured | Verified | #363 run 47631044258: `mac` 7 min 28 s wall. Duo shards 31–37 min (runs only where D-011 says) |
| libtailscale leaks R-007 A2/A7 | Implemented, verified | `patches/0001-fd-ownership.patch` (upstream #76 verbatim, #69 ported to the pin) with tests. Both leaks reproduced on the pin, fixed by the patch |
| Listener leak found in review R-008 | Implemented, verified | `patches/0002-listener-cleanup.patch` + regression test. Fails on the old cleanup. Patch tests 13/13 |
| Packaging | Implemented, verified | Universal macOS slice (arm64 + x86_64, Intel kept), iOS and Simulator slices. `MeowTailnet.xcframework`: dynamic framework, only `_tailscale_*` exported, macOS versioned bundle. Every slice signs and passes `codesign --verify --strict`. PrivacyInfo from the binary's imports, NOTICES for all linked modules. `ts_omit_logtail` enforced by the build. Go 1.27 needs macOS 13: the Mac Receiver keeps 12.0 with a run-time gate |
| Integrated Tailscale in the apps (ADR-003) | Implemented (#375, 2f05ab38), verified on the host | Off by default. Tailscale's own sign-in page; URL never shown or logged. Device approval, sign-out, retry. `dlopen` only when turned on. Routes only to peers of the running node; no VPN, route or DNS change on the device. Knock, pairing and media go through the node. The observed source is the tailnet peer, never 127.0.0.1. Relayed media is classified Remote with tunnel cost. Explicit QUIC is refused, never silently turned into TCP. Bounds: per device, total, and pending dials. Hands connections only to MeowDisplay's own listeners. Settings section shown only when the framework is embedded |
| Tailscale verification | Verified (host), **Blocked** (real tailnet, devices) | 41 host tests. 2 + 7 mutations caught. Interop: two real nodes through the `dlopen` path against a local test control plane, all checks pass (sign-in, peers, relays both ways, 29 MiB/s, reconnect 309 ms, confirmed logout, no login URL in output). Type-checks: Mac app target (304 files), and the Tailscale set for macOS 12, macOS 14 and iOS 16.4. Not done: a full Xcode build with the framework embedded, a real tailnet, any device |
| Transport/QUIC through the node | Investigated, recorded | The C API relays TCP streams only. QUIC would need tsnet's UDP path (`ListenPacket`/`DialUDP`), which the C API doesn't expose. ADR-003 decision 7 |
| Codex reviews at boundaries | Done | R-008 (Tailscale app integration): 1 High, 7 Medium fixed, 1 Low by design. REVIEWS.md |
| #281 Duo correctness | **Partial** | Resolution half is by design: one published mode, and HiDPI enforcement re-selects @2x every 2 s. Desktop Size is the control. Rotation needs physical QA (not authorized) |
| Android 2.0 coverage | Implemented (#368 9c0cfc4a), verified locally and in CI | Audio off/on and Max FPS recorded and replayed in the v2.0.0 core; 2 Kotlin mutations caught. Streaming negotiation is TCP to 2.0. **Not covered**: window workspace, clipboard and files. Their messages start from receiver requests, and the recorder doesn't drive those yet |
| Performance | **Partial** | #373 (Annex-B splitter, session 2) opened as a draft with green CI. No further optimization this session |

## 2. Open PRs (all drafts into dev, CI as of the end of the session)

| PR | Head | CI |
| --- | --- | --- |
| #363 CI redesign | 4382419e | green, Duo included |
| #364 fast reconnect tests | 5ddcaa0f | green |
| #365 capture recovery test | 81e28cef | green |
| #368 Android 2.0 guard + sender messages | 9c0cfc4a | `mac`, `android` green, `ios-duo` pending at last check |
| #371 host behavior | 43edac96 | green |
| #372 #370 launch crash | 2ce176c1 | green |
| #373 Annex-B splitter | 39eb325f | green, Duo included |
| #374 integration check (DO NOT MERGE) | 27614bec | green except the intended `conventional` |
| #375 integrated Tailscale | 2f05ab38 | first run pending |

## 3. Owner decisions

1. Merge order into dev (the #374 order: #371 → #363 → #364 → #365 → #368 → #373 → #372). #375 comes after, and
   only if Tailscale is to ship.
2. Whether integrated Tailscale ships (ADR-001 open decisions 1–3). If yes:
   - the release jobs must build and stage `MeowTailnet.xcframework`;
   - test on a real tailnet with the owner's account and devices;
   - decide whether to keep carrying patches 0001/0002 until upstream merges tailscale/libtailscale#69 and #76.
3. Whether to extend the Android 2.0 recorder to receiver-initiated messages (workspace, clipboard, files).

## 4. Not done, and why

- Physical-device tests, simulators, a real Tailscale account, releases, website: not authorized.
- Further streaming optimization: time went to the Tailscale integration and its review.
- #281 rotation: needs a physical Duo.

## 5. Storage

Internal disk fell from 9.6 to 8 GiB. About 400 MiB was the clang module cache, written to the user cache folder by
local `swiftc` runs. The rest was not traced. Nothing was deleted, because the cache is shared. The scripts now keep
their module cache on T7. T7 has 12 GiB free. The storage-floor override was not used.
