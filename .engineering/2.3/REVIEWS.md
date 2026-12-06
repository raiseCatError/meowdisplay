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
