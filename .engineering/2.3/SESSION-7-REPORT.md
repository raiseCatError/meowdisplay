# MeowDisplay 2.3 — session 7 report

The combined QA candidate is `codex/23-session7-qa` at `3576db03b354223ca8a93585512c3e2992dc738d` (tree `0cf1ca67e701bd560e30cc22c1c2246fd3099262`). [Full development CI](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849) checked out this commit directly. The integration branch `dev` contains both Android compatibility changes. Tailscale and adaptive streaming are open drafts awaiting review and physical QA.

## Commits and CI identity

| Branch / PR | Source head | Merge or tested checkout | Verification |
| --- | --- | --- | --- |
| `android/23-granted-remote-finder` [#383](https://github.com/raiseCatError/meowdisplay/pull/383) | `563b905c07d0a25c0c5e03af10d994dfbe75a253` | dev merge `cfcb8752802cc22ca8cfbfc4d0d10308b2243147` | [Green](https://github.com/raiseCatError/meowdisplay/actions/runs/47804441416) on `ac4fbd45b64084fe3e401b506213242094282e4b` |
| `android/23-clipboard-transfer` [#384](https://github.com/raiseCatError/meowdisplay/pull/384) | `f16787bd9e3eedeeaffc1fd2a033a9dbac9ef34b` | dev merge `710451ec8d9eff0f369dbd9dff8eb30609ac6230` | [Green](https://github.com/raiseCatError/meowdisplay/actions/runs/47865920391) on `245b4312a1cf0df9d453105ab6dc161dfe109e02` |
| `feature/23-embedded-tailscale` [#375](https://github.com/raiseCatError/meowdisplay/pull/375) | `26ed01507ae8084e481ba9508712223e93d425ee` | `91f4d0469e9a779df794679752821980e21c8936` | [Green](https://github.com/raiseCatError/meowdisplay/actions/runs/47881151865) |
| `feature/23-tailscale-release-integrity` [#382](https://github.com/raiseCatError/meowdisplay/pull/382) | `6f6f8c64131c648378fc8da735e17de87c55a53a` | `baa0f112469a300d6b7444ec342e38896772b9d3` | [Green on attempt 2](https://github.com/raiseCatError/meowdisplay/actions/runs/47881167403/attempts/2) |
| `codex/23-adaptive-feedback` [#385](https://github.com/raiseCatError/meowdisplay/pull/385) | `aefe711610c74f58551de7a4134d54f5739cbda7` | `eb03528107a83d6bb4652440218ebb7acb2790d7` | [Selected checks green](https://github.com/raiseCatError/meowdisplay/actions/runs/47873115796) |
| `codex/23-session7-qa` | `3576db03b354223ca8a93585512c3e2992dc738d` | Same checkout, parents #382 and #385 | [Full suite green](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849) |

Claude's six completed sessions and partial seventh supplied the implementations, prior reviews, QUIC retention correction and notices fix. The takeover verified the source and release evidence, merged the two authorized PRs with head matching, refreshed both Tailscale branches, and implemented and tested the adaptive changes. The combined commit descends from both the #372 Mac launch fix (`295adb9a3a8146a5f6752faa0e7726e5eb544517`) and the integrated #381 QUIC fix (`039ece896cb1669ccee87b4528b6011237672e66`).

## Android compatibility

At approved #383 head `6b33f78a7d8b3edbecf94904d8940d86465adea3`, enclosing DEBUG directives already covered the test property, setter and override. Two focused Debug tests passed. The Release sender built with neither identifier in its binary, compared with seven and nine occurrences in Debug. The fresh verification commit preserved the approved tree. The earlier successful run on an obsolete synthetic merge was excluded.

#384's reconciled tree equals approved `7b8f28775ce3791007886821bca1c114541048ae`. Its three-file delta covers the Swift recorder, the fixture and the Kotlin replay against the published v2.0.0 core. Two focused Mac tests passed. The recorder uses stored Always Allow consent and a private named pasteboard. Checks cover inline data, the 28,000-byte ranged read, end-of-read, digests and both transfer directions. Real-window selection, capture and input remain in the device matrix. [Commands and merge evidence](SESSION-7-CHECKPOINT.md)

## Framework and release integrity

The QA run built the framework from libtailscale `da5e102031f151a30e3534766ac23a903cc6f79d` using pinned Go 1.27.4, ran all three carried patch regressions, compared linked dependency notices, and checked provenance and packaging. The Go toolchain archive digest is `91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4`. Release builds of the universal Intel/Apple-silicon sender and Mac receiver, and the device iOS receiver, passed app bundle, slice, privacy and embedding verification. Mac loader and absent-framework tests passed, as did off-by-default startup, mounted DMG validation fixtures and release-tooling checks. The Go framework floor is macOS 13 and iOS 16.4. The existing Mac receiver fallback covers macOS 12. [Framework job](https://github.com/raiseCatError/meowdisplay/actions/runs/47890743849/job/146880107777)

The isolated IPA rehearsal used an ad-hoc fixture with a real framework and the unmodified stage and verification steps. It verified framework and IPA digests. The reconciled and combined trees preserve the tested `scripts/tailscale` tree `d56efa41de788f6dbb5d9c48dc52f549fc19bd83` and `release-ios.yml` blob `a07f113fe65bcd13cc5a1206371f489363fef599`. Actual signed distribution DMGs and the store IPA still need final artifact verification. Existing identity pinning, pairing, input consent, secure state, logout, bounds and manual Tailscale remain subject to their prior reviews and the device checklist. The corrected fixture is present. R-009 and TS-07 retain their recorded dispositions. [Prior reviews](REVIEWS.md) · [Physical tailnet checklist](TAILNET-QA-CHECKLIST.md)

## Adaptive streaming

Two production defects reproduced. Counting send-gated frames as encoder shortage caused unnecessary capture restarts. Receiver thermal evidence also survived reconnect. The existing controller now attributes only the explained part of a delivery deficit to the send gate, retains direct encoder pressure, clears stale receiver evidence and immediately uses the sender's current thermal and power state. The protocol, manual profiles, legacy bypass and tuning thresholds are unchanged.

| Gradual 22 to 8 Mbps synthetic trace | Baseline | Candidate |
| --- | ---: | ---: |
| First policy change | 124 s | 122 s |
| Time below starting quality after recovery | 118 s | 96 s |
| Modeled send drops | 297 | 129 |
| Policy changes / raster restarts | 14 / 6 | 10 / 0 |
| Direction changes | 1 | 3 |
| Modeled unique FPS | 58.3 | 59.1 |

Seven focused macOS suites passed 147 tests. Performance Lab passed 44 software selftests and matched its golden report. The standard simulation comparison remained stable. A burst with a synthetic 6 MB keyframe reached the three-frame send cap, rejected 87 frames and cleared pending work across migration. The separate host QUIC microbenchmark retained 1 KiB after drainage; the recorded best of five runs took 9.77 ms for the copy path and 4.66 ms in place during concurrent build activity. Those values measure the component. Display latency, energy, field congestion and physical thermal response still need matched device measurements.

Reproduce the synthetic comparison from the mission worktree using `t7run bash .engineering/2.3/tools/adaptive-session7.sh <source-worktree>`, first on `039ece89` and then on `aefe7116`. Run `t7run tools/perf-lab/selftest` from the source tree. The first independent reviewer identified mixed network/encoder pressure and a hot sender on reconnect. Both reproduced and gained regression coverage. A follow-up reviewer hit its usage limit. T7's low-space guard prevented a subsequent local review. A final independent verdict remains open. [Experiments and trade-offs](SESSION-7-ADAPTIVE.md) · [Focused review brief](SESSION-7-QA.md)


## Hosted runner recovery

On the first #382 attempt, GitHub could not assign hosted runners to the framework job, Apple build and first Duo shard. Shard 2 stopped because its producer was cancelled. The dev push also lost one Duo shard before it acquired a runner. The affected #382 jobs and dependents passed on attempt 2. The combined run passed on its first attempt. [#382 rerun](https://github.com/raiseCatError/meowdisplay/actions/runs/47881167403/attempts/2)

The dev shard's failed-only retry exposed a separate CI bug. GitHub relabeled a reused Apple job as attempt 2, although it uploaded only ios-sim-products-1. On [draft #387](https://github.com/raiseCatError/meowdisplay/pull/387), branch `codex/ci-producer-attempt`, the upload step records its execution attempt. The waiter and shard verdict both require a successful upload and a valid attempt no newer than the job. A stale shard still fails. Both checks use the same parser.

On the first revision, a [real consumer-only rerun](https://github.com/raiseCatError/meowdisplay/actions/runs/47991430502/job/147246516800) downloaded attempt 1 and passed its UI tests, exposing the same incorrect assumption in the aggregate check. Replaying those actual job records against the revised verdict passed. The final head `78b45022a3fea93ea1694f77520ba342d3317790` passed [current-head CI](https://github.com/raiseCatError/meowdisplay/actions/runs/48003763347/attempts/1). A [targeted rerun of the aggregate alone](https://github.com/raiseCatError/meowdisplay/actions/runs/48003763347/job/147283953352) then verified both shards on attempt 1's products under copied attempt-2 job records. The CI repair remains a separate draft, outside the verified product candidate. On the immutable dev workflow, a new attempt scheduling the real producer and consumers together cleared the original push. [Dev attempt 3](https://github.com/raiseCatError/meowdisplay/actions/runs/47881121854/attempts/3)

## Owner decisions

1. Review the exact #375, #382 and #385 ranges above and run the consolidated physical QA plan against the combined commit. Include Intel/fallback launch, external and embedded tailnet, admission and input consent, Android 2.0 Window Mode, and measured adaptive latency, quality and energy. Record the framework digest, OS versions, devices and transport. [QA plan](SESSION-7-QA.md)
2. Review the iOS signing/upload environment migration and decide its protection rules. Verify the digest-bound distribution artifacts and resolve the false-positive secret alert. Integration, promotion and publication each require owner authorization. [Credential scope and migration](SESSION-7-ENVIRONMENTS.md)
3. For an earlier Mac crash fix, the public Mac baseline is v2.2.0 at `6287a6002a3dda7fa28cac510231db3f6317e9fb`. The iOS release already uses 2.2.1. A candidate 2.2.2 can backport only #372's two-file commit `2ce176c1136d29e259e7f4849a39b3674b5eff55`. Verify on macOS 27.2.1 and approve a Mac-only release procedure separately. [Hotfix lineage and verification](SESSION-7-HOTFIX.md)

Hosted CI provided the final verification after the T7 guard stopped local builds. The remote refs above are authoritative. The earlier worktrees under `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/` may be behind these refs. The main press-kit checkout was left untouched. No local simulator, physical device, real tailnet enrollment, distribution signing, release or environment change was used.

One focused CLI test briefly used the macOS temporary directory and automatically removed its output. Further local tests excluded that case and hosted CI ran it. Three initially started subagents were stopped under the repository rule. The independent adaptive findings came from a separate read-only Codex review.
