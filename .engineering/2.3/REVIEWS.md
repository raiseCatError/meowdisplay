# Reviews

## R-001 (2026-12-05): Codex, CI redesign `origin/dev..d75775f8`

Reviewer: Codex (`codex exec -s read-only`), told not to boot simulators. Brief and full output:
T7 `scratch/23-mission/reviews/ci-redesign-{brief,codex}.md`. The reviewer reviewed GitHub Actions
behavior statically. It could not run the Python suite in its read-only sandbox (it needs temporary
repositories). That suite passes here (164 tests after the fixes).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | The required checks no longer build the iOS receiver for devices. A compile error inside `#if !targetEnvironment(simulator)` (MetalVideoRenderer's presented handler) would pass `mac` and `promotion-gate`. | **Fixed** in 5c651c97. `apple-builds` builds the receiver unsigned for `generic/platform=iOS` as its last step, so Duo never waits for it. The reserved-region gate checks the device app and the Simulator app. `dev_anchors.IOS_BUILD_STEPS` requires the device build. |
| 2 | Medium | A failed-jobs re-run can rebuild `apple-builds`' products and keep an earlier Duo pass. The promotion gate would accept a Duo result for products it never tested. | **Fixed** in 5c651c97 with a simpler mechanism than the suggested artifact IDs. Artifacts are already named by attempt. `apple-builds` outputs `products_attempt` (the attempt it uploaded), `ios-duo` outputs the attempt it downloaded, and `promotion_gate.judge` requires them to be equal. `promotion-gate` needs both jobs, so it re-runs whenever `apple-builds` does. `verify` (release publication) requires `promotion-gate`'s success in the newest attempt, so it inherits the check. New tests: `test_duo_must_have_tested_this_runs_simulator_products` and `test_both_jobs_report_the_products_attempt`. |
| 3 | Medium | `mac` can pass when `changes` fails. | **Rejected.** When `changes` fails, every worker job falls back to a full run (`needs.changes.result != 'success'`). A pass then means strictly more coverage than a classified run. The pre-split `mac` job had the same fallback and the same result. Failing the required check on a classifier fault would block merges with no gain in coverage. |

Confirmed by the reviewer: the required check names are preserved. A CI-file change forces a full
run against an old-layout anchor, and the new anchor reader requires worker evidence. `actions: read`
is the only new permission, and no new secret is added.

## R-002 (2026-12-05): Codex, Duo sharding `514b170b..30e0c08b`

Brief and output: T7 `scratch/23-mission/reviews/duo-shards-{brief,codex}.md`. Static review plus
29 targeted Python tests in its sandbox (the full suite needs temporary directories that its sandbox does not allow).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | `plan ... \| tee` hides a planner failure (no pipefail), so the shard skips every test step and passes | **Fixed** in 634536c3: no pipe. The verdict also requires a passed test step in every shard whose plan has tests |
| 2 | High | The verdict compared the shard's job attempt, not the artifact it downloaded; a shard could test older products and pass | **Fixed** in 634536c3: the test step's name carries the downloaded attempt, and the verdict requires it to equal `apple-builds`' latest attempt |
| 3 | High | A re-run of only `apple-builds` leaves an old `ios-duo` pass that the dev anchors credit | **Fixed** in 634536c3: `ios-duo` needs `apple-builds`, so it re-runs and fails against the new attempt |
| 4 | Medium | Shard 1 checked only one passing test per class, so one method could drop silently (this was already true before the split) | **Fixed** in 634536c3: every method is named and must pass or skip |
| - | Static | `-only-testing` has precedence over `-skip-testing` (Xcode 27.1 man page), so shard 1 might run everything | **Fixed**: per-method `-only-testing` for both shards |
| - | Static | The snapshot match differs from the subscript (title, value, placeholder) | **Fixed**: matches those too. The tree order of duplicate matches is not guaranteed. Accepted: the controls have unique names |
| - | Static | The verdict fails on one transient API error | **Fixed**: 4 tries with back-off |
| - | Static | Depends on the default matrix leg names `duo-tests (N)` | Accepted: a rename fails closed, and the tests pin the names |

## R-003 (2026-12-05): Codex, device-first builds `30e0c08b..f23dd81e` and CI-05 `test/23-fast-reconnect-tests`

Brief and output: T7 `scratch/23-mission/reviews/round3-{brief,codex}.md`. The reviewer worked statically and
reproduced the anchor and `mac` verdicts with mocked job records. It started no simulator and ran no xcodebuild.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| A1 | Medium | `iOSUITests/` selected only `ios_ui`. A failed device build next to a green Duo could advance the `ios_ui` anchor, and the next docs-only dev push could then pass `mac` | **Fixed** in 6403a449: `iOSUITests/` selects `ios_build` and `ios_ui`. Test added in test_classify_pr_paths |
| A2 | Medium | The SDK gate turned a failed `find`, `nm` or interface `grep` into "not referenced" or "not declared" | **Fixed** in 6403a449. The gate stops on any `nm` error or `grep` status other than 0 or 1, and it requires at least one inspected binary. Five cases were checked under /bin/bash 3.2 |
| B1 | Low | Reconnect tests: the headroom fell from about 16.5 s to 8.8 s | **Fixed** in 5ddcaa0f: the `eventually` bounds are 20 s, so the headroom is the same as before. A pass still takes about 1 s |
| B2 | Low | Calculator: a stride cap at 32 would pass the shorter sheets | **Fixed** in 5ddcaa0f: the test asserts `checkpointStride` for 100, 2,495, 2,501 and 100,000 lines |
| B3 | Low | QUIC: a cap of the 30 s goodbye timeout at 1 s would pass the new test | **Accepted.** The production timeout constant is unchanged, and the four-second bound to reach the waiting state stays. Checking the full 30 s again would cost the 4 s this change saves |

## R-004 (2026-12-05): Codex, Duo test fixes `6403a449..8d7397ac` and the #258 sequence test (2cb615f0)

Brief and output: T7 `scratch/23-mission/reviews/round4-{brief,codex}.md`. Static review, plus 13 shard tests in its sandbox.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| A1 | Medium | Touching up to three times in `openSettings` can hide a first-touch wake regression after a rotation or a Settings transition | **Mitigated** in af6e94fa: the shard step emits a `::warning::` with the number of extra touches. One-touch reachability stays asserted by the app-menu fixture, the orientation loop and the fold checks. The reviewer confirmed that a second touch can't toggle the controls off (the touch clears the idle state and restarts the 9 s countdown) |
| A2 | Low | The failure path still read `debugDescription`, which can stall | **Fixed** in af6e94fa: the Settings/Keyboard search reads the same single snapshot |
| - | Confirmed | Shards 26/7, every one of the 33 methods assigned exactly once under every class selection | - |
| B1 | Medium | System stops only hit committed streams; no late callbacks for retired streams | **Fixed** in 81e28cef: stops also hit an installed, uncommitted stream; retired streams deliver late callbacks that must change nothing (a `release()` identity mutation now fails at seed 3, step 234) |
| B2 | Medium | The fake's stop never fails; MacSender's discard stop can throw and leave a stream running; `wasCurrent` bookkeeping is not modelled | **Documented** as a limitation in the PR. That needs a MacSender-level seam and is out of scope for a test-only change |
| B3 | Medium | `committedWhileStopped` could not fail; the restart check ran only after a full stop | **Fixed** in 81e28cef: removed; recovery must reach a *running* live stream inside the session (a "dead stream left in the slot" mutation now fails) |

## R-005 (2026-12-05): Codex, Duo settle and wake changes `af6e94fa..2aa2e901`

Brief and output: T7 `scratch/23-mission/reviews/round5-{brief,codex}.md`. Static review plus local stubs for the
timestamp, shell-exit and zero-test cases.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | Medium | The orientation loops ignored the wake helper's result, so Settings could be untappable and pass | **Fixed** in 602a4b24: both loops assert the result (stricter than the old existence-and-frame check) |
| 2 | Medium | The retry can hide a first-touch regression after a rotation, a dismissal or on a fold | **Accepted, owner decision** (D-010): each extra touch is a workflow warning. Making warnings fail the shard is a one-line change if the owner wants it |
| 3 | Low | A bad `DUO_BOOTED_AT` (empty, future, clock jump) could skip the settle or sleep out the job | **Fixed** in 602a4b24: validated (digits, not future, under an hour old), and the loop is bounded by its own clock. Five cases tested under bash |
| 4 | Low, pre-existing | GitHub runs the step with `-e`, so a failed xcodebuild exited before the checks and the warning | **Fixed** in 602a4b24: `set +e`; the step computes its status |
| - | Confirmed | Shard plans 26/7 unchanged; a non-empty shard with zero tests fails; 600 s overrides the 300 s default and no maximum clamps it | - |

## R-006 (2026-12-06, session 2): Codex, tiers, touch probe, countdown, calculator `602a4b24..02dc8fc4`

Brief and output: T7 `scratch/23-mission/reviews/s2-round1-{brief,codex}.log/.md`. Static review (the
reviewer's sandbox could not write the T7 temp folder, so it did not run the Python suite).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | Medium | A dev push whose `changes` job fell back to full CI still succeeds, so the planner chose the 7-test platform suite | **Fixed** in be0033f4: `changes` outputs `full=false` only after the classifier's own selection, `full=true` from every fallback; the platform suite needs `false` (empty, as from an older job, is unsure). Tested, including the empty case |
| 2 | Medium | The probe counted only surface touches: a touch an overlay wrongly took (window got it, surface did not) still read as dropped and was retried | **Fixed** in 43edac96 + 23e34f9a: the probe also counts window touches (a recognizer that fails at once, never delays or cancels); a retry needs both counts unchanged; an unreadable probe fails without claiming a cause. Runtime behavior of the window recognizer is verified by the next Duo run only |
| 3 | Medium | A platform pass on dev can close the integration issue a complete-suite failure opened, without re-running the failed test | **Accepted, documented**: complete runs on dev happen only when classification is unsure; the promotion gate still requires the complete suite before main or a release. Owner decision if the issue should stay open until a complete run passes |
| 4 | Medium, pre-existing | `@available(...) func testX()` on one line was invisible to the shard planner: in neither shard nor any expected list | **Fixed** in be0033f4: attributes with arguments parse; tested |
| 5 | Low | With `qzq` and `n` defined, typing the internal placeholder `qzqvaqzq` gives a different (equally wrong) answer than before | **Rejected**: input that spells a placeholder collided before as well (with a different name); the old tie order came from Dictionary order and was not stable either. Recorded; a placeholder alphabet users can't type would close it |
| 6 | Low | A disabled DEBUG probe was still created on the first touch | **Fixed** in 43edac96: callers check `isEnabled` first |
| - | Confirmed | No stale-task race in the countdown (cancellation, clock origin and hold check on the MainActor); promotion rejects `platform-suite`; a missing platform test fails the plan; calculator equality and lexer unchanged | - |

## R-007 (2026-12-06, session 2): Codex round 2, Tailscale, Android guard, Annex-B

Ranges from 83d3b467: `feature/23-embedded-tailscale` ..b159b540, #368 ..06e42b4d, `perf/23-streaming-bench`
..39eb325f. Brief and output: T7 `scratch/23-mission/reviews/s2-round2-{brief,codex}.md`. Static review, plus
the reviewer's own model check of the Annex-B scan (88,573 short inputs).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| A1 | High | Closing a tsnet listener could act on a recycled descriptor number while an accept still held it | **Fixed** a30417af: closed once, only after every accept has returned; `close()` only shuts it down |
| A2 | High, upstream | libtailscale keys accepted-connection cleanup by a descriptor it already closed; a reused number skips cleanup of an earlier connection (Go-side socket and tailnet conn leak) | **Open, upstream** (the #21934 family). Not fixable from Swift. Blocks shipping: patch the pinned commit through the build overlay or wait for upstream |
| A3 | High | Two starts, or start and logout, could race (two nodes on one state dir, erased state under a start); cancellation could leave a node running | **Fixed** a30417af: start, close and logout run serialized in unstructured tasks, in call order |
| A4 | High | A peer record outlived its loopback socket, so a reused port could name the old peer; a literal loopback remote was accepted | **Fixed** a30417af: the record goes before the descriptors close (test checks it is gone when the app sees EOF); loopback addresses refused (test). Contract: look the peer up while the connection is open |
| A5 | Medium | `closeAll` left outbound ports waiting; a negative timeout could wait forever; the timeout path freed its slot before closing | **Fixed** a30417af: 100 ms polls check `closed` (test: ends in < 2 s), timeout clamped, close before unreserve |
| A6 | Medium | Start, status and listen ran blocking C calls on the caller's executor | **Fixed** for the adapter (a30417af). `deliverInbound` still connects synchronously to 127.0.0.1: callers use the accept thread; recorded |
| A7 | Medium, upstream | A partial `recvmsg` in libtailscale's accept can leak a received descriptor | **Open, upstream**, as A2 |
| A8 | Medium | The build script moved an existing checkout to the pin before checking it | **Fixed** a30417af: only a fresh clone is checked out; another commit or any change (ignored files too) is refused (both checked) |
| A9 | Medium | The interop harness could print a live test login URL in a failure message, and its leak check did not run when a check failed | **Fixed** a30417af: URLs withheld from messages; the leak check always runs |
| A10 | Low | A relay whose sockets could not get SO_NOSIGPIPE still relayed | **Fixed** a30417af: it ends at once |
| B1 | Medium | The fixture recorded an already-admitted sender with `newConnection: true`; the live first hello passes false before the invitation is answered | **Fixed** 208c1275: first-connection hello, then the real `sessionInviteResponse` path, then admission |
| B2 | Medium | Video Off was never recorded (the app's handler was missing), and the replay's collapsed state lists could pass without the lock or Video Off messages; `Other` was accepted blindly | **Fixed** 208c1275: the app handler is stood in by `setVideoEnabled`; the replay checks each step's events; types 2.0 ignores are an explicit list after `StreamSettingsWire`. Three fixture mutations caught |
| B3 | Medium | `wakeInfo`'s install ID, IPv4 and subnet had no stand-ins | **Fixed** 208c1275 |
| B4 | Medium | Deleting the fixture turned the CI step into a skip | **Fixed** 208c1275: the step fails if the recording or the replay test is missing |
| C | - | Annex-B splitter: no findings | - |

## R-008 (2026-12-06, session 3): Codex, integrated Tailscale in the apps `df99d591..533db129`

Brief and output: T7 `scratch/23-mission/reviews/tailnet-integration-{brief,codex}.md`. Static review at the
transport/security boundary. No path was found around pinned TLS, pairing confirmation, input authorization
or the knock's pin resolution when the bridge reaches a MeowDisplay listener. Fixes in 2f05ab38 (draft PR #375). Verified: `TailnetRelayTests` 14 + `IntegratedTailnetTests` 27 pass;
each fix reverted on its own (7 mutations) fails a test; patch tests 13/13; interop all checks (which also found a
real bug fixed in 2f05ab38: on macOS dyld names the framework under `Versions/A`, so `isLoaded` missed it).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | The node offered 9001/9003/9004 for its whole run and the bridge connected to whatever held 127.0.0.1:port: with the display role off or Pair over Remote closed, another local service on that port was reachable from the tailnet | **Fixed**: `TailnetServing` records the app's own listeners (ready → serving; failed, cancelled, or Pair over Remote closed → not, only by the listener that holds the port); the bridge refuses (`notListening`) and closes before connecting. Tests: bridge and controller refusal, nothing reaches the port; owner semantics. Mutation (gate off) caught. Residual: the gap between a listener's cancel and its `.cancelled` callback (Pair over Remote is cleared synchronously) |
| 2 | Medium | The peer record was keyed by source port only and the lookup accepted ::1: a local ::1 (or other-port) connection with the same source port inherited a relay's tailnet peer | **Fixed**: keyed by (source port, app port); the lookup needs the connection's local endpoint and accepts only 127.0.0.1 / ::ffff:127.0.0.1. Tests for ::1 and other app port. A relay that closed before a path update has no record: that connection is already over |
| 3 | Medium | A route chosen through the node could fall back to the OS path when the node stopped before the dial | **Fixed**: `TailnetRoute.resolve` with a chosen node never falls back; it fails. Test: slot chosen, node stops, resolve fails, no connection. Same-IP in a system VPN and the node: by design (ADR-003 decision 4), the pin decides identity. libtailscale's OS dialer: only reached for hosts Swift routed as peers |
| 4 | Medium | `remoteEndpoints` put system IPv4 before the node's; Android 2.0 tries the first IPv4 only | **Fixed**: the node's addresses first. Mutation caught |
| 5 | Medium | A new node could start while the old one closed or signed out (two adapters, one state dir; an old sign-out could erase the new state and publish `.off`); sign-out ignored the logout and erase results | **Fixed**: closes and sign-outs run in one queue the next node waits for; a late "off" doesn't hide a new run; `logout()` erases and then throws `logoutUnconfirmed` when the local API didn't accept it; the UI says so. Tests + mutation caught |
| 6 | Medium | Per-peer bound counted addresses (dual-stack = 2 buckets); outbound C dials ran before any slot and could pile up | **Fixed**: inbound bound keyed per device (its lowest address from the node's status); at most 8 dials wait on the node. Tests (bridge, controller) + mutations caught. Accepted: tailnet peers share the app's pre-auth slots (8 knock, 1 pairing attempt) as LAN peers do |
| 7 | Medium, upstream | Listener teardown keyed by the C-side number: if C's number was reused before cleanup, the old listener's Go socket leaked | **Fixed** downstream: `patches/0002-listener-cleanup.patch` (cleanup closes its own socket once, removes only its own entry) + regression test |
| 8 | Medium | tsnet reads `TS_AUTHKEY`, `TS_AUTH_KEY`, `TS_CONTROL_URL` from the environment; raw library errors reached the UI (status) and logs (pairing dial) | **Fixed**: every `TS_*` variable is removed before `dlopen` (the Go runtime copies the environment at load); `Failure.description` omits libtailscale's message; a failed status shows "not running". Tests |
| 9 | Low | Release jobs don't stage the xcframework, so releases leave the feature out | **By design** until the owner decides to ship (ADR-001) |

## R-009 (2026-12-06, session 4): Codex, Tailscale packaging and supply chain `ddb3f5d0..bece10d6` + the patch-test retry

Brief and output: T7 `scratch/23-mission/reviews/s4-packaging-{brief,codex}.md`. Read-only; Codex could not
create scratch space, so the scratch-dependent verifiers were reviewed statically. Fixes in 6119fc52 (#375).
Verified after the fixes: packaging mutation tests 15/15 caught (two new: unsigned app in a signed check, app
for another platform), release workflow checker, Ruby release tests 202/0 failures, Python CI tests 197 OK.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | Mac and iOS release workflows upload the framework under the same artifact name in one release-candidate run: the second upload fails | **Fixed**: `meowtailnet-mac-<attempt>` / `meowtailnet-ios-<attempt>`; SHA-256 check kept |
| 2 | High | The post-build check compares the exported framework with the staged copy the build could change | **Partly fixed**: release jobs verify a separate reference copy (`$RUNNER_TEMP/meowtailnet-reference`, `MEOW_TAILNET_REFERENCE`) and fastlane compares against it. **Open**: the final Mac DMG has no MeowTailnet identity check; CI's `tailnet-apps` still compares with the build directory |
| 3 | High | XcodeGen comes from a mutable Homebrew formula in the jobs that hold signing and upload credentials | **Open, owner decision**: pre-existing release design, not introduced by #375. Fix: pin and verify XcodeGen, generate before the credentialed job, give the upload key to an upload-only step |
| 4 | Medium | A platform-only rebuild rewrites BUILD-INFO.txt beside an older XCFramework | **Open**: CI and release always build all platforms then the XCFramework; matters only for local partial rebuilds and cache provenance |
| 5 | Medium | The cache key omitted the patch-test script, so a retry-only change could skip it | **Fixed** |
| 6 | Medium | The bundle verifier skipped signature checks for unsigned apps and took the platform from the app | **Fixed**: `MEOW_TAILNET_REQUIRE_SIGNED=YES` and `MEOW_TAILNET_PLATFORM` from fastlane |
| 7 | Medium | macOS framework signed without hardened runtime; the DMG gate requires it | **Fixed**: `--options runtime` on macOS. Xcode's export behavior not verified (no release run) |
| 8 | Medium | Notices check accepts empty license bodies and lists arm64 dependencies only | **Open** |
| 9 | Medium | The `TestGetRemoteAddr` retry retried any failure and overwrote logs | **Fixed**: retries only `conn N: short read: 0`, keeps each attempt's log, fails at once otherwise |
| 10 | Low | Tool failures (otool, lipo) could read as "absent"; negative fixtures accept any error | **Fixed** for tool exit status and thinning; fixtures asserting the specific rejection: partly |

**Open shipping gate tracked here: the `TestGetRemoteAddr` flake.** Upstream's test fails without our patches
(8/100) and more often with them (22/100; builds with 0001: 14/100 vs 4/100 without). Patch 0001 (fd
ownership) probably widens an upstream race. Not explained. Details: SESSION-4-LOG.md, Tailscale 9.

## R-010 (2026-12-06, session 5): Codex, the R-009 root cause and patch 0003 round 1 (`d0bf1728`, `87c1ae93`, `5812b943`)

Brief and output: T7 `scratch/23-mission/reviews/s5-r009-{brief,codex}.md`. Verdict: the evidence strongly
supports the Darwin `unp_gc` diagnosis. Keep 0001. Hold 0003 until its teardown is fixed. All five findings
were answered by the v2 rework in #375 5212d203 (TAILSCALE.md session 5).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | A full listener queue blocks `Sendmsg` while it holds `sendMu`, so teardown cannot wake it and every retained copy is stranded | **Fixed**: no lock across `SendmsgN`; the loop is a counted user of the socket; `shutdown()` wakes it; `TsnetClose` shuts its listeners down. Test `TestASendBlockedOnAFullQueueIsWokenByShutdown` |
| 2 | High | A failed receive (EMSGSIZE, truncated record) pins the sender's copy; the app's accept loop ends and the listener stays open | **Fixed**: sequence-numbered records release by number; partial, short send and EMSGSIZE are terminal; the app closes the listener when its loop ends. Tests for partial, lost descriptor, EAGAIN, and a Swift test |
| 3 | Medium | Teardown drains in-flight copies while a `TsnetAccept` already holding `ln` is still receiving | **Fixed**: receives register under the map lock; the drain waits for the last one. Test `TestTeardownKeepsInFlightCopiesUntilAReceiveUnderWayEnds` |
| 4 | Medium | `fstat` identity can collide or fail silently | **Fixed**: listener-local sequence numbers replace identity |
| 5 | Medium | Swift `Listener.close()` publishes `closed` before `shutdown`; the number can be reused in between (pre-existing) | **Fixed**: `shutdown` under the listener lock |

Each fix has a mutation that its test catches (7 of 7, `s5/r009/mutate-v2.sh`).

## R-011 (2026-12-06, session 5): Codex, packaging and supply chain (`2da96f76`, `575258bd`, `d5525781`, #377)

Brief and output: T7 `scratch/23-mission/reviews/s5-packaging-{brief,codex}.md`. Fixes in #375 779e1c44 and
#377 53f54de4. After the fixes, the packaging suite caught 32 damaged builds out of 32, with the intact ones passing (re-run on 5212d203; DMGs
not mounted locally, unmounted copies checked). Two cases are new: an x86_64 slice
without the runtime flag, and a second build-info header).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | `tailnet-apps` exports `MEOW_TAILNET_REFERENCE` to the packaging suite, so the plain-DMG case fails (reproduced locally) | **Fixed**: the suite clears both variables and sets them per case |
| 2 | Medium | Publication's digest exception is not bound to the bytes `verify-artifacts` checked; `record` re-downloads by pattern | **Open**: carry verify-artifacts' hashes (or artifact IDs) into `record` and publication. Needs a release-workflow change and a release candidate to test |
| 3 | Medium | The iOS reference is writable by the build it checks (same runner user) | **Open**: verify and upload the IPA in a fresh job that stages its own reference from the framework job's digest. Owner decision: it changes the credentialed iOS release job |
| 4 | Medium | Fail-open verifier paths: helper without its exec bit, `find` status lost, `codesign \| grep -q` under pipefail | **Fixed**: helper required when a reference exists, `find` output captured with status checked, entitlements captured before matching |
| 5 | Medium | Hardened runtime, authority and timestamp checked on the host architecture only | **Fixed**: `codesign --architecture` per slice in both verifiers; mixed-signature fixture built with lipo |
| 6 | Medium | Notices parser: first magic anywhere, rows outside the record, `=>` ignored; license text not compared | **Partly fixed**: strict parser (16-aligned header, inline flag, uvarint lengths, sentinels, Go version, exactly one header, `=>` rejected); tests assert the intended diagnostic. **Open**: comparing notice text with the license files of the verified module sources |
| 7 | Medium | The workflow checker enforces text order, not execution; mutable tools still reachable (setup-ruby bundler cache, runner tools) | **Open**: needs one unconditional entry point per job that the checker can require. Recorded for the owner; the two release jobs use SHA-pinned actions and `Gemfile.lock` has checksums |
| 8 | Low | The XcodeGen installer accepted a failing version command | **Fixed** (#377 53f54de4) |

Still needs a real signed release candidate: Developer ID export behaviour (does export keep the runtime
flag; checked at export time by `verify-app-bundle.sh`), notarization, and mounting the real DMG in CI.
No reproducibility claim is made for the framework build.

## R-012 (2026-12-06, session 5): Codex, patch 0003 round 2 (`5212d203`)

Brief and output: T7 `scratch/23-mission/reviews/s5-r009-round2-{brief,codex}.md`. The first attempt stopped
when Codex's provider flagged its web search of kernel sources (`s5-r009-round2-codex-attempt1.log`). The
second attempt reviewed local files only. Verdict: the rework protects the ordinary single-reader handoff and
fixes the Swift shutdown race. Hold 0003 for the cases below. Fixes in #375 8c8cc43c (Go, packaging) and
a373b373 (app).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | Concurrent `TsnetAccept`s can interleave reads and split one record between them (pre-existing, now also breaks sequence release) | **Fixed**: `recvMu` serializes reads; `broken` stops every read after a damaged record; shutdown takes no part in it. Tests `TestConcurrentAcceptsEachReadAWholeRecord`, `TestNoAcceptReadsAfterADamagedRecord` |
| 2 | High | `TsnetClose` can miss a listener that `TsnetListen` publishes after the snapshot | **Fixed**: `server.closed` set in the snapshot's critical section; `publish` refuses and `TsnetListen` unwinds. Test `TestAListenerIsNotPublishedAfterItsServerClosed` |
| 3 | High for C callers that close concurrently | An accept under way reads the integer fd that C may close and reuse | **Documented** in `tailscale.h` (never close while an accept is under way). The apps' `Listener.close()` already follows the rule. Not changed for other C callers |
| 4 | Medium | A listener torn down between accept and `getremoteaddr` gives a nil address; a failed accept loop leaves the service dead while the tailnet reports running | **Fixed (second part)**: the app closes all listeners when one loop ends unexpectedly, and the next poll reopens every service. Mutation caught by `testAListenerWhoseAcceptFailsIsClosedAndOpenedAgain`. **Accepted (first part)**: it happens only while the listener is being torn down. Cost: when it happens, connections bridged on the other services are closed too. That case is rare (C's descriptor table full, or a partial record) |
| 5 | Medium | After a terminal failure, queued rights stay on C's end until C closes it | **Documented** in `tailscale.h`; the app closes the listener when its loop ends |
| 6 | Medium | The 0001 marker `main.newConn` exists upstream (introduced in session 5 when v2 dead-stripped `recvAcceptRecord`) | **Fixed**: 0001's `recvAcceptRecord` is the production reader again; `build-libtailscale.sh` refuses a marker that the pinned source defines (checked against the pristine tree: today's markers pass, `main.newConn` and an upstream method are refused) |
| - | Low | `SO_NOSIGPIPE` error ignored | **Fixed**: `TsnetListen` fails on it |
| - | Test evidence | The drain test registered a receive by hand; the mutation driver counted any failure | **Fixed**: `TestTeardownDuringARealAcceptKeepsItsConnectionLive` goes through a real `TsnetAccept`. `mutate-v3.sh` counts a mutation only if its own test prints `--- FAIL` or times out: 12 of 12. **Not changed**: the full-queue test infers blocking from 100 ms, and the server-close test uses a listener with no workers. Mutations still catch both |

Verified after the fixes: 25 patch tests pass, `TestGetRemoteAddr` 10 of 10, race detector clean,
`verify-framework.sh` ok on the rebuilt framework (stable Xcode 27.1), packaging suite 32 of 32,
Swift `IntegratedTailnetTests` 28 of 28.

## R-013 (2026-12-07, session 5): Codex, patch 0003 round 3 (`8c8cc43c`, `a373b373`)

Brief and output: T7 `scratch/23-mission/reviews/s5-r009-round3-{brief,codex}.md`. Verdict: receive framing and
the marker are resolved, the evidence makes the fix for the original Darwin failure credible, but hold for the
findings below. Fixes in #375 bf2e216e (Go) and 928a1361 (app).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | My round-2 app fix: if an accept loop ends while `open()` awaits the next listen, the late listener joins the next generation with a closed bridge, and the tailnet reports running with nothing usable | **Fixed**: one generation per `open()` attempt; a late listener of an invalidated attempt is closed. Test `testAnAcceptLoopEndingWhileTheNextServiceOpensStillReopensEveryService` fails without the guard |
| 2 | High | `TsnetClose` returns early when `started` is still false while a first `TsnetListen` starts the server; the server keeps running behind a closed handle; `started` unsynchronized (upstream) | **Fixed**: `beginStart` before every start, refused after `beginStop`; `TsnetClose` waits for a start under way (`Start` is idempotent) and closes it. Test `TestAClosedServerStartsNothing` |
| 3 | High | Concurrent failed accepts race on `server.lastErr` (upstream) | **Fixed**: `server.mu` guards it. Test `TestConcurrentFailedAcceptsOnOneServer` under `-race` |
| 4 | Medium | One listener failure closes the shared bridge: active sessions and pending outbound ports end | **Accepted, owner to confirm**: rare (C's descriptor table full, or a partial record); reopening restores accepts. Per-service retry is the alternative |
| 5 | Medium | Pumps of records drained without acceptance wait for the peer to close | **Accepted**: upstream before 0003 behaves the same (the sender closed its copy at once) |
| 6 | Medium | A listen whose `socketpair` fails leaks its tsnet listener (upstream) | **Fixed** |
| - | Test evidence | The full-queue mutation was caught only by the global timeout | **Fixed**: the test fails by its own bounded assertion; `mutate-v4.sh` counts only the named `--- FAIL` line: 14 of 14 |

Verified after the fixes: 27 patch tests, `TestGetRemoteAddr` 10 of 10, race clean; `verify-framework.sh` on the
rebuilt framework; packaging 32/32; Swift `IntegratedTailnetTests` 29/29.

## R-014 (2026-12-07, session 5): Codex, patch 0003 round 4 (`bf2e216e`, `928a1361`)

Brief and output: T7 `scratch/23-mission/reviews/s5-r009-round4-{brief,codex}.md`. **Verdict: patch 0003 credibly
resolves R-009's Darwin descriptor-handoff failure; round-3 findings 1, 3 and 6 are resolved; the opt-in
MeowDisplay path is ready for physical-device and real-tailnet QA.** Codex held full sign-off of the ownership
patches for the C API's lifecycle gaps below. All three were fixed in #375 (see the commit after 928a1361).

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | High | `TsnetStatusJSON`, `TsnetLoopback` and the Funnel helper start the server outside the start gate; close then leaves it running (upstream) | **Fixed**: every call that can start the server passes one gate (`start()`, or `beginStart`/`endStart` around tsnet's own validate-then-start) |
| 2 | Medium | Regression from round 3: after a first listen that tsnet rejects, `TsnetClose`'s `Start()` initialized the node during teardown | **Fixed**: close no longer calls `Start`; it closes the gate and waits for any call inside it, then `Close` (which handles a server never started). Test `TestClosingAfterARejectedListenStartsNothing` (no state written); `TestCloseWaitsForAStartUnderWay`. The mutation restoring `Start()` in close is not run: it would start a real node |
| 3 | Medium | `TsnetUp` waiting for login is not cancelled by close (upstream; the apps do not call it) | **Fixed**: a per-server context that `TsnetClose` cancels first |

Verified: 29 patch tests, `TestGetRemoteAddr` 10/10, race clean; 16 of 16 mutations, each failing its own test
(`mutate-v5.sh`); 100/100 `TestGetRemoteAddr` on round-3's build (v4). Round-3 items 4 (one listener failure
closes the bridge) and 5 (drained pumps wait for the peer) are acceptable residuals for the off-by-default
option per Codex; physical QA should check reconnect after listener recovery and release on node shutdown.

## R-015 (2026-12-07, session 5): Codex, patch 0003 round 5, confirmation (`66d3f468`)

Brief and output: T7 `scratch/23-mission/reviews/s5-r009-round5-{brief,codex}.md`. **Verdict: R-009 is resolved;
the ownership patches are safe to ship behind MeowDisplay's off-by-default Integrated Tailscale option, pending
physical-device and real-tailnet QA.** All three round-4 findings are resolved; no internal lock cycle and no
refusal of a valid open handle.

One new limitation, C callers only, **not fixed**: a standalone C caller that gives `tailscale_set_logfd` a
blocking pipe it never drains, makes the first (starting) call on one thread and `tailscale_close` on another,
now has close wait for that start, which waits on the pipe. MeowDisplay never sets a log fd (it discards library
logs before startup), so the apps cannot reach it. Recorded for an upstream submission of 0003.

Mutation evidence saved for independent checking: `scratch/23-mission/s5/r009/mutate-v5.log` (16 of 16, each by
its own `--- FAIL` line).

## R-016 (2026-12-07, session 5): Codex, relay peer-record ordering fix (`283608c8`)

Context: CI run 47695763109 on #375 66d3f468 failed `TailnetRelayTests.testThePeerRecordEndsWithTheConnection`
(CI-RESULTS.md session 5). The cause was an ordering bug from session 3 (2f05ab38). The first relay direction to
end shut both sockets down, and the peer record went only when the second direction ended, so the app could see
EOF while its source port still named the tailnet peer. 283608c8 adds `TailnetFDRelay.onEnding`. It runs once,
under the relay lock, before either `shutdown`, and the bridge removes the record there.

Brief and output: T7 `scratch/23-mission/reviews/s5-relay-{brief,codex}.md`. **Verdict: no blocking issue.** Lock
order is sound: nothing holds the bridge lock and then takes a relay lock, and there is no re-entry. Every
path (peer close, app close, cancel, `closeAll`, unprotected start, `cancelNow`) reaches the callback before either
shutdown. The token check, per-peer slot and relay bound are unchanged.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | Low | The peer-record test can still pass with the old ordering when the second direction finishes before the lookup | **Fixed** (a77e72ef): `testNeitherSideSeesTheEndBeforeTheRelaysRecordsAreGone` blocks `onEnding` and requires that the app reads no end until it returns. Shutdown-first and the old drop-at-last-end ordering each fail it 20 of 20 runs; the fixed code passes 50 of 50 |
| 2 | Info | Pre-existing, not from this change: the app can accept the loopback connection after `connect()` returns but before the bridge publishes the record, and then gets nil | **Not fixed; recorded for the owner.** It fails closed: the app refuses a connection it cannot name. A fix binds the loopback socket first, publishes the record by its port, then connects; that changes `connectLoopback` and needs its own test. Physical QA should watch for refused first connections |
| 3 | Info | A peer that sends and closes before the app accepts: the app reads the queued bytes but gets nil once teardown begins | Accepted. The old code had the same window: the second direction ended almost at once. MeowDisplay's tailnet connections are long-lived sessions |

Evidence: widening the old window by 100 ms in a scratch copy fails the CI test 20 of 20. The fixed code passes
300 of 300 runs, and 20 of 20 with the same window widened. The 54 tailnet host tests pass (swiftc + xctest,
stable Xcode 27.1). Scripts: T7 `scratch/23-mission/s5/relay/`.

## R-017 (2026-12-07, session 6): Codex, release integrity for #375 (`a77e72ef..bfcebe0e`)

Brief and output: T7 `scratch/23-mission/reviews/s6-release-integrity-{brief,codex}.md`. **No High.**

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| M1 | Medium | The iOS `build` job held the App Store Connect key | **Fixed** (02ddd99d): a `number` job alone reads the next build number with the key; `build` signs only and has no ASC secret (checker-enforced) |
| M2 | Medium | A malformed digest line passes plain `shasum -c` | **Fixed** (02ddd99d): `--strict` plus 64-hex line checks in record, sign-feeds and publication. Confirmed locally: exit 0 without `--strict`, exit 1 with it |
| M3 | Medium | Checker gaps: `\|\| :`, commented commands, default shells, verify-ipa outputs, bound-upload conditions, run-time artifact names, job/workflow env | **Fixed** (02ddd99d): a rule and a regression test for each; workflow checker tests 37 |
| M4 | Medium | The recorded iOS build number was the build job's claim | **Fixed** (02ddd99d): `verify-ipa` reads bundle id, version and build from the IPA; `record` records what it read |
| L1 | Low | `go list` in notices ignored the quiet-logs overlay | **Fixed** (02ddd99d) |
| L2 | Low | Notice header ambiguity; artifact names collide on rerun | Accepted, documented: both fail closed. Tailnet artifacts are now named per `run_attempt` |

## R-018 (2026-12-07, session 6): Codex, TS-07 record-first redesign (`2a5e559d`)

Brief and output: T7 `scratch/23-mission/reviews/s6-ts07-{brief.md,codex.log}`.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | Medium | Binding 127.0.0.1:0 and publishing before `connect()` lets a same-user `SO_REUSEADDR` wildcard bind take the port; a local socket that connects first would be named as the tailnet peer | Fixed in 17184cc5 (pending record, made live only after the bridge's own connect succeeds; impostor test, EADDRINUSE confirmed with a Python probe), then **dropped with the redesign** (R-020) |
| 2 | Low | `closeAll()` can return while an in-flight delivery still has a visible record | Pre-existing start-before-cancel ordering; cleaned up through `onEnding`. Accepted |

## R-019 (2026-12-07, session 6): Codex, TS-07 pending-record fix (`17184cc5`)

Brief and output: T7 `scratch/23-mission/reviews/s6-ts07b-{brief.md,codex.log}`.

| # | Severity | Finding | Outcome |
| --- | --- | --- | --- |
| 1 | Medium | A lookup waiting on a pending record can outlive the connection it was asked for: if that connection ends and the bridge's connect then succeeds on the reused tuple, the waiter returns the bridge's peer for the old connection. Source-level; not reproduced on Darwin | **Dropped with the redesign** (R-020) |
| 2 | Low | The 1 s synchronous wait could stall the main actor or the `receiver.video` queue on a pending collision | Dropped with the redesign |
| 3 | Low | The impostor test does not order lookup entry, accepts any error, and its bridge capture is a retain cycle | Dropped with the redesign |

## R-020 (2026-12-07, session 6): Codex, TS-07 closure at `a77e72ef`

Brief and output: T7 `scratch/23-mission/reviews/s6-ts07c-{brief.md,codex.log}`. **No actionable findings: close
TS-07 by analysis and drop both redesign commits.**

The accept-before-record gap exists at the TCP level, but no production lookup can observe it:

- The Mac's remote connect-request looks up the peer in its pinned TLS `.ready` handler
  (`Mac/OpenSidecarMacApp.swift` ~1891-1919).
- The receiver holds incoming connections until TLS is ready and installs its path handler only when it adopts
  the connection (`Shared/ReceiverPipelineActor.swift` ~602-641, 762-769). Its `.ready` work classifies the route
  again (`Shared/StreamReceiver.swift` ~2854-2856). Both host effects run on one serial queue, and each looks
  the peer up when it runs.
- `.ready` needs handshake bytes. They flow only through the relay, which starts after the record
  (`Shared/TailnetRelay.swift` ~175-194).

This corrects R-016 finding 2: no caller refuses a connection because of the gap, and no label shows it
transiently. The impostor issue (R-018) existed only in the redesign; the baseline publishes after the
bridge's own `connect()` succeeds. Redesign patches: T7 `scratch/23-mission/s6/ts07/redesign/`; the local branch
`fix/23-tailnet-peer-record-first` (worktree `23-ts07`) is not pushed.

## R-021–R-025 (2026-12-14): Claude, section 3 reviews of `codex/23-reviewed-integration` 841abbf2

- R-021 window, receipts, hello (#395–#397): no defect. Receipts reach the Mac on TCP and QUIC through
  the frame pipeline; the window resets per connection. Low risk, not fixed: a mid-session move to a
  slower path without a reconnect keeps the old 10 s minimum and is throttled until it ages out; TCP
  always reconnects on a route change. The idle-expiry follow-up is #401.
- R-022 account display (#391, #398): no defect. Not logged or stored; #399 resets the reveal when the
  account changes.
- R-023 address list (#390): no defect. Reports without `node` still decode; a rate-limited first send on a
  new connection is retried by the 2 s ping.
- R-024 verifier `__LINKEDIT` (#392): no defect. Fails closed on fat-64, signed or malformed input; only
  the 8-byte vmsize is masked, bounded by 1 MiB of reservation.
- R-025 device-QA tooling (#394): no defect. Installs need a rollback folder and refuse a changed
  designated requirement. #393's Release check is automated by #402.
- Discovery tag (#399): HKDF of the Mac's public key, 32 bits, in the built-in node's host name. Visible
  to the tailnet's members and admins and the coordination server, stable across renames and tailnets
  (a linkable device marker there), and not usable to derive the key. Trust never comes from it: the
  receiver's pinned verify rejects an impostor before sending its own certificate. Someone in the
  tailnet with four or more nodes using the tag makes discovery give up (falls back to reports and
  typed addresses); accepted. Read lazily, only when the framework is present (46b27203).

## R-026 (2026-12-14): resume after a still screen over Built-In Tailscale

Measured locally with net-lab's new sender-idle case (#401 cc9f96ad), 150 ms one-way, 6 Mb/s. After the
Mac sends nothing for longer than one TCP retransmission timeout, the first frames arrive about 1.5 s old
(steady state 317 ms), with or without the delivery window, after 3 s idle as after 12 s, and in the
first 2 s of every new connection. Cause: the embedded node's TCP (gVisor netstack,
`pkg/tcpip/transport/tcp/snd.go` `sendData`) cuts the congestion window to its initial 10 segments after
idle > RTO (RFC 5681 4.1); a key frame then needs 3-4 round trips. Neither Tailscale's netstack options
nor gVisor expose a setting. Base, Codex and #401 behave the same here; the window then clears the
backlog within 2 s, where without it frame age reaches 2.5 s. Not fixed: a keep-warm on still screens or a
gVisor patch needs measurements on real remote paths (latency vs. radio/power cost) first. Plain Wi-Fi
(few-ms RTT) is unaffected in practice.

## R-027 (2026-12-15): Claude, review of Astra's #403–#409 together

Merged in the order #404, #408, #405, #406, #407, #403, #409 onto `codex/23-integration-candidate`
(branch `integration/2.3-remote-candidate`); no textual conflicts. Local, owner's Mac, Xcode 27.1:
Mac tests 4797 run, 0 failed, 3 skipped (Accessibility, Screen Recording, opt-in); iOS app builds for the
generic simulator. No defects found. Checked overlaps:
- #405/#406 endpoint store: #405's mutation lock calls `TrustStore.cachedPin`, which takes only the
  snapshot lock and is never held across calls; Forget removes the pin before the endpoint entry, so a
  late report fails the pin check. No lock-order inversion. #406's snapshot keeps the same pin and age checks.
- #403/#407 IntegratedTailnet: #407 closes listeners and relays on needs-login/approval; `poll` reopens
  them when running with no listeners and no bridge, so re-authorization restores inbound without relaunch.
- #403/#409 settings: consistent; #409's `@AppStorage` default (true) matches `isEnabled`'s default.
- Verifier: probe keys carry pin and node ID; stale completions are dropped after `invalidate`;
  "not answering" waits for the peer's last probe.
Found while reviewing #404: net-lab's run.sh lacked `TailnetEndpointFilter.swift` (needed since #399), so it
could not build against the candidate or dev after the stack; fixed in #401 3f0899c9.

## R-028 (2026-12-15): Claude, review of Astra's #410–#412

Merged after #403–#409 on `integration/2.3-remote-candidate` (80a6094c); the three touch disjoint files.
Local: Mac tests 4801 run, 0 failed, 3 skipped; iOS builds. No defects found.
- #410 ReceiverPipelineActor: opting out of auto-reconnect stops extended recovery that is already past
  the quick attempts; a dormant schedule now wakes once at its deadline, so the path monitor is released.
  `stopRemoteRecovery` also runs when only the monitor remains. Status changes only from reconnectFailed.
- #411 MacSender cursor: the cache key is the TIFF bytes plus display size, image size and hot spot, so a
  size or hot-spot change re-sends the sprite (the old hash ignored both and could collide). A generation
  counter drops a sprite encoded before a reset (lock, reconnect, capture rebuild). Lock is held only for
  copies, never across encoding.
- #412 TrackpadTouchTrail: one expiry task whose deadline moves forward, instead of a task per sample;
  @MainActor, so no race on `expiresAt`. Faded taps are dropped during long gestures; touches are cancelled
  when the recognizer is removed.

## R-029 (2026-12-15): Built-In Tailscale never starts while another VPN refuses traffic outside its tunnel

Found investigating QA build 9000117's device run (builtin-latency and builtin-balanced: "no session
reached the Mac"). The Mac's Settings showed "Built-In Tailscale stopped (timed out)". The node retried
every 15 s and never reached the control server. Cloudflare WARP was connected (Exclude-only mode) for the
whole run, per WARP's own service log. On Apple platforms tsnet's `netns` pins every socket the node opens
to the physical default interface (en0). WARP refuses traffic that bypasses its tunnel: `curl --interface
en0` to a DERP server is refused in 2 ms, and through the system's routes it connects. A throwaway node
(fresh state, no login completed) through the app's own framework never reached control in 20 s;
with `TS_BIND_TO_INTERFACE_BY_ROUTE=1` it had a login URL after 2 s.

Not a regression in #399 or #403–#410: 9000114's and 9000117's MeowTailnet binaries are identical with
signatures removed, and the node fails before any of those PRs' code runs (discovery, paired-node
routes, #407's re-authorization path and #410's recovery all need a running node). 9000114 passed on
2026-12-10, when WARP was not blocking. The pin exists for nodes that own a TUN device; a tsnet node
owns none, and tailscaled turns netns off in userspace networking. Fix: #417, patch 0004 (netns off
in `TsnetNewServer`), with a regression test in the patch tests that fails without it. The node's state copy was not started
(no second instance of the owner's identity); the QA harness and route selection were not at fault.

**Status (2026-12-15 13:08 IST): resolved, physically verified for the tested WARP configuration.**
QA build 9000118 (candidate 0d6095c6, which contains #417) on the owner's Mac and iPhone, with Cloudflare
WARP connected in the same Exclude-only setup: WARP healthy, the default route through its tunnel, and
the Tailscale control server refusing en0-pinned connections in 3 ms (the failing condition). Built-In
Tailscale started and held its control and relay connections from WARP's tunnel address.
builtin-latency and builtin-balanced both PASS over Remote / Built-In Tailscale (TCP), each held 180 s
with 0 reconnects; results in `/Volumes/XcodeBuilds/QA/results/9000118-r029`. Scope: this WARP mode on
this Mac. Other VPNs, and WARP modes that tunnel everything, were not tested. #417 still needs the
owner's merge (section 1 of RELEASE-READINESS).
