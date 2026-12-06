# Integrated Tailscale: research notes (TS-01)

Status (session 2, 2026-12-06): dependency build, native boundary, adapter, lifecycle, interactive login and
transport interop are implemented on `feature/23-embedded-tailscale` (b159b540) and verified against a local
test control server; nothing is linked into the apps. See ADR-002 for the design as built and what is not
verified. Session 1's research notes follow. Sources were read on 2026-12-05 through the GitHub API.

## Session 2: dependency build and measurements (2026-12-06)

Branch `feature/23-embedded-tailscale` (from origin/dev 83d3b467), commit 4c21a7c6:
`scripts/tailscale/build-libtailscale.sh OUT macos ios ios-sim`.

- Pins: Go 1.27.4, darwin-arm64 archive checked against its published SHA-256 before unpacking;
  libtailscale da5e1020 (go.mod: tailscale.com 1.106.3). `GOFLAGS=-mod=readonly`, `go mod verify`,
  `GOTOOLCHAIN=local`, `GOENV=off`, `-trimpath`. The script refuses a checkout at another commit or
  with local changes. Output: `libtailscale.a` per platform, `tailscale.h`, and `BUILD-INFO.txt`
  (the pins, the tags and `go list -m all`, 677 lines).
- Build tags: `ts_omit_logtail` plus 60 other `ts_omit_*` for features MeowDisplay never uses
  (SSH, Taildrop, Drive, web client, serve, exit node and route advertising, and so on).
- Targets: macOS 14.0, iOS 16.4, iOS 16.4 Simulator; arm64 only (an x86_64 Mac slice is not
  built yet: the Mac sender is universal, so this is open, see below).

Measured on this Mac (Apple silicon, Xcode 27.1), with a 40-line C probe that starts a node against
an unreachable control URL (`http://127.0.0.1:9`), waits 3 s and closes it:

| | Default tags | Trimmed (the script) |
| --- | ---: | ---: |
| Probe linked and stripped, macOS arm64 | 20.76 MB | 18.44 MB |
| Same, iOS arm64 / iOS Simulator arm64 | not built | 17.57 / 17.70 MB |
| `libtailscale.a` (unstripped archive) macOS / iOS / Sim | | 24.5 / 23.4 / 23.4 MB |
| First start (cold page cache) | 1,088 ms | 1,412 to 2,580 ms |
| Start, warm | 5 to 9 ms | 6.5 to 7.3 ms |
| RSS before start, 3 s after | 5.8, 29.3 to 30.2 MB | 6.0, 22.5 to 23.0 MB |
| Close | 58 ms | 1.7 ms |
| State directory after the run | `tailscaled.state`, `tailscaled.log.conf`, log buffers | `tailscaled.state` only |
| Build, all three platforms, empty module cache | | 141 s |

So the cost of the option is about 18 MB of app size per architecture and about 17 MB of memory
while a node runs (none while it is off: nothing is started). Startup is dominated by the first page-in
of the Go runtime; the node's own start is under 10 ms. CI impact: none until a job builds the
archive; building it in CI would add about 2.5 min with an empty cache (cacheable by the pins).

### Privacy finding: logtail (disclosed to the owner)

A default tsnet build starts logtail, which uploads the node's logs to `log.tailscale.com`. The first
five probe runs this session (2026-12-06 about 04:20 to 04:35Z) used the default build, so they most
likely sent short startup logs there: a random log ID, the probe's hostname "meowdisplay-probe", OS
and build details, and connection attempts to 127.0.0.1:9. No account, key, credential, address book
or user data existed to send. Every build since uses `ts_omit_logtail`, and the trimmed probe's state
directory confirms no log configuration was created. **Rule: every libtailscale build MeowDisplay
makes or ships carries `ts_omit_logtail`;** the script hard-codes it first in its list.

### Open from the dependency step

- x86_64 macOS slice (the Mac sender ships universal): add `GOARCH=amd64` and `lipo`, or gate the
  option to Apple silicon. Not decided.
- PrivacyInfo.xcprivacy and an xcframework (upstream #20992) are needed only when the app links it.
- Upstream issues #21005, #21167, #21220 and #21934 still apply to the adapter (table below).

## Upstream state (verified 2026-12-05)

- `tailscale/libtailscale` (BSD-3-Clause): last push 2026-12-03 (`go.mod` bumped to tailscale.com 1.106.3).
  The repository has its issue tracker disabled; libtailscale issues are filed in `tailscale/tailscale`.
- Its `swift/` folder holds **TailscaleKit**: a Swift 6 package around the C archive. It provides
  `TailscaleNode` (up/close), `Listener`/`IncomingConnection`, `OutgoingConnection`, a URLSession
  loopback proxy, and an experimental `LocalAPIClient` (`watchIPNBus`). Makefile targets: `macos`,
  `ios`, `ios-sim`, `ios-fat`.
- C API (`tailscale.h`): start, up, close, set_dir, hostname, authkey, control_url, ephemeral,
  getips, `dial(network: "tcp"|"udp")`, `listen`, `accept` and `getremoteaddr` (which hand out
  socketpair fds), loopback (SOCKS5 proxy plus LocalAPI credentials), status_json and errmsg.
- Interactive login: watch the IPN bus for `browseToURL` and open it. No auth key is needed, so no
  shared secret ships in the app. This matches the brief: Tailscale's own login, and no MeowDisplay
  auth server.

## Open upstream issues that affect us (tailscale/tailscale)

| Issue | Effect on MeowDisplay | Workaround |
| --- | --- | --- |
| #20992 TailscaleKit.xcframework rejected at App Store upload (ITMS-91053); no macOS slice | Blocks App Store distribution as built upstream | Build the framework ourselves with a PrivacyInfo.xcprivacy in each slice. Package the macOS slice as a correct versioned bundle (avoids error 90238) |
| #21005 `down()` calls `tailscale_up()`; no `tailscale_down` | Disconnect must not use `down()` | Use `close()` to tear down (one shipping App Store app does this, per the thread) |
| #21167 `tailscale_close` returns while `tailscale_up` stays blocked | Cancelling during login can hang a task | Bound `up()` with our own timeout and drop the node handle; never block the main actor |
| #21220 `watchIPNBus` long poll fails every 60 s on an idle tailnet | Log noise and re-arm churn | Use our own URLSession config with a long `timeoutIntervalForRequest` (fix proposed upstream as libtailscale#62) |
| #21934 accepted connections not cleaned up when their fd number is reused | Possible leak or misrouting on the listening (Mac) side | Pin a libtailscale commit that has the fix, or close accepted fds ourselves |
| #21878 TailscaleKit lags client releases | Security-update cadence | Pin a commit, track tailscale.com releases, rebuild on our side |

## Fit with MeowDisplay's transports (preliminary, needs code reading)

- MeowDisplay uses Network.framework: `NWListener`/`NWConnection` with TLS identity pinning over TCP,
  and QUIC over UDP (`_meowdisp-q._udp`), with TCP fallback for older peers.
- tsnet connections are plain fds, which Network.framework cannot adopt. Candidate bridge: a
  loopback relay (tsnet fd to a `127.0.0.1` port that the existing NWListener/NWConnection uses), or
  NWParameters' SOCKS5 proxy configuration (iOS 17 / macOS 14) through `tailscale_loopback`.
  SOCKS5 CONNECT carries TCP only, so the integrated path would probably be TLS over TCP first, with
  QUIC over tsnet UDP as a later step. TLS pinning and input consent stay end to end, so the relay
  sees only ciphertext.
- Connection direction today (docs/architecture/PROTOCOL.md §6.17 and the knock section): the
  receiver opens a pinned mutual-TLS knock to the Mac on port 9003, and the Mac dials back to the
  receiver's listener on 9001 (media, TCP or QUIC). Tailscale addresses are exchanged as routing
  hints (`remoteEndpoints`) on an admitted session and bound to the peer's pin. They never grant trust.
  The Mac reads the system Tailscale through `tailscale status --json` (Mac/TailscaleDiscovery.swift).
- So an embedded node needs **both** directions on each side. The receiver listens on 9001 and dials
  9003 over tsnet. The Mac listens on 9003 and dials 9001 over tsnet. Mixed setups (embedded receiver
  with a Mac on system Tailscale, or the reverse) work at the IP level if both nodes are in one tailnet
  and its ACLs allow these ports. The embedded node advertises its own 100.x/fd7a: addresses through
  the existing `remoteEndpoints` message, which needs no protocol change.
- Read 2026-12-05 (origin/dev): the code already has the bridge pattern an embedded node needs.
  `Mac/USBTLSBridge.swift` turns a usbmux tunnel into a one-shot loopback TCP listener. MacSender
  dials it with the same `TLSConfigurator` path as LAN and Remote, so the splice carries ciphertext
  only and adds no trust boundary. A tsnet fd (from `tailscale_dial` or `tailscale_accept`) fits
  the same shape: an fd-to-NWConnection byte splice in place of the usbmux NWConnection.
- Outbound dials (Mac to receiver 9001, receiver knock to Mac 9003) can skip a custom relay. Use
  `NWParameters` with `ProxyConfiguration(socksv5Proxy:)` and the credentials from
  `tailscale_loopback`, so TLS runs in Network.framework through the tsnet SOCKS5 proxy. That
  needs macOS 14 and iOS 17; check the deployment targets (the Mac receiver targets macOS 12,
  #241). Fall back to the fd splice below that.
- Inbound (receiver listening on 9001, Mac on 9003) needs `tailscale_listen` plus a splice into the
  existing NWListener. The listener then sees 127.0.0.1 as the source. Two consequences:
  1. The Mac's knock handler dials back in this order (`handleRemoteConnectRequest`): Bonjour,
     the saved Remote hint, then the **observed source host**. With a relay, the source is
     127.0.0.1. Embedded mode must pass the real peer (`tailscale_getremoteaddr`) as the
     observed host and dial it through the node (a new `ConnectionTarget` route), never through
     the system stack. It must never treat 127.0.0.1 as the peer.
  2. Per-address limits (for example the Android receiver's `maxPendingPerHost`, audit F-3) would
     count every tailnet peer as one address. Give the relay its own bound, or key the limits by
     the tsnet remote address.
- No protocol change is needed. The embedded node advertises its 100.x/fd7a: addresses through
  `remoteEndpoints`, and pins and input consent stay in force end to end.
- Next step: a design note (ADR) with the module boundary (`TailnetNode` protocol, a fake for
  host tests, the libtailscale adapter behind a build flag that is off by default), then a host
  test of the splice with a socketpair standing in for the tsnet fd. Still no binary dependency.

## Constraints carried from the brief

- Off by default, with no Tailscale activity, prompts or connections unless enabled. Existing manual
  Tailscale/VPN paths stay. Being on the same tailnet never grants trust or input. No real enrollment
  without the owner's consent. Pin by commit with checksums, and never download binaries at build time.

## Session 4: packaging, release path and findings (2026-12-06)

Detail in SESSION-4-LOG.md (Tailscale 1-10) and REVIEWS.md R-009. Owner QA: TAILNET-QA-CHECKLIST.md.

- CI: job `tailnet-apps` (required by the promotion gate) builds or restores the xcframework, runs the patch
  tests on a build, verifies the framework, runs the packaging mutation tests and builds the Mac sender, Mac
  receiver and iOS app with `MEOW_REQUIRE_TAILNET=YES`, then checks each bundle, loads the framework and
  launches with the option off.
- Release: `tailnet-framework` job (no secrets) per platform; signing jobs fail closed on a missing or changed
  archive, keep a verified reference copy and fastlane `check_tailnet` compares the signed export with it.
  No release was run.
- Found and fixed: `git apply` inside a checkout skipped every path and exited 0, so in-repo builds had
  neither patch while BUILD-INFO recorded both; the logtail check could never fail (`grep -q` + pipefail).
  The verifier now requires a function each patch adds (`PATCH_SYMBOLS`) in every architecture.
- Load cost on a host process (Apple silicon): +5.1 MiB, +7 threads, dlopen 1.2 s.
- **Open (shipping gates)**: the `TestGetRemoteAddr` flake and its link to patch 0001; Codex High 3
  (XcodeGen in credentialed jobs) and the rest of High 2; notices completeness; real-tailnet QA by the owner.

## Session 5: R-009, the `TestGetRemoteAddr` short read (2026-12-06 UTC)

**Mechanism (shown in C, without Go).** libtailscale's accept loop sends each accepted connection's descriptor
to C over the listener's Unix socketpair (`sendmsg`, SCM_RIGHTS), then closes its own copy. In transit, the socket is held only
by the message. On Darwin, when any Unix-domain socket closes while descriptors are in flight, the kernel
schedules its in-flight descriptor collector (`unp_gc`). During `recvmsg`'s externalize window it can treat
the in-transit socket as garbage and flush it (`sorflush`). C then receives a live descriptor number whose
socket reads EOF: "conn N: short read: 0". Patch 0001 closes more sockets sooner, so the collector runs more
often, which explains why 0001 raised the failure rate. It is not a bug in 0001.

Evidence (T7 `scratch/23-mission/s5/r009/`):

- `kern/unpgc.c`, C only: when the sender closes first, 34 and 190 EOFs per 100,000 transfers without
  churn, and 538 and 483 with a thread churning Unix socket closes. When the sender keeps its reference
  until receipt: 0 EOFs in 400,000 transfers.
- `cmp/summary.txt`, round-robin, prebuilt test binaries, `TestGetRemoteAddr` 100 runs each: unpatched 5
  failures, 0001 alone 11, 0002 alone 0, 0001+0002 12, 0001+0002+0003 0 (Fisher p = 0.0003 against
  0001+0002). `cmp/P123-extended.log`: 300 of 300 passed.
- Regression test `TestAcceptedConnectionsSurviveConcurrentUnixSocketCloses`: 513 EOFs in 20,000 rounds
  without 0003, 0 with it.
- What would falsify it: an EOF with the sender still holding its copy. None in 400,000 C transfers, 400
  `TestGetRemoteAddr` runs or the regression test.

**Fix: patch 0003.** The sender keeps its copy until C has received the record. Round 1 used `fstat` socket
identity and a send mutex. Codex round 1 (REVIEWS.md R-010) found five problems: a lock held across a send
that could block forever, a failed receive pinning the copy, a teardown drain racing an accept already under
way, identity collisions, and a Swift shutdown race. The v2 rework (#375 5212d203):

- No lock is held across `SendmsgN`. The accept loop is one of the listener socket's two users, so the
  socket stays open while it sends. `shutdown()` wakes a blocked send and closes the tsnet listener.
  `TsnetClose` calls it for every listener of the server. `SO_NOSIGPIPE` is set on the Go end on Darwin
  (Linux uses Go's EPIPE handling).
- Each record carries a listener-local sequence number in its last 8 bytes (IP field: 56 bytes). A record
  read whole releases the sender's copy by its number, even when its descriptor was dropped. A short send, a
  partial record or EMSGSIZE is terminal for the listener. EAGAIN before any byte is not, so non-blocking C
  callers still poll.
- `TsnetAccept` registers itself (`receiving++`) under the map lock. The last user's drain waits until no
  receive is under way.
- Swift: `Listener.close()` shuts the descriptor down under its lock, and the app closes a listener whose
  accept loop ended.

Verified locally: the patch tests pass (21 tests), including six new deterministic tests, one for each path.
`TestGetRemoteAddr` passed 10 of 10 in the script and 100 of 100 in a separate run of the v2 build. The
race detector was clean. Seven mutations of the patched source each failed their test. The Swift
`IntegratedTailnetTests` passed 28 of 28 (swiftc and xctest on the host).
Codex round 2 (REVIEWS.md R-012) held 0003 again. Its findings: concurrent accepts could split a record,
`TsnetClose` could miss a listener being published, the 0001 marker was upstream's too, and the app left a
dead service reported as running. The v3 fixes (#375 8c8cc43c, a373b373):

- One accept reads at a time (`recvMu`), and none after a damaged record.
- A closed server publishes no listener.
- The C close rules are in `tailscale.h`.
- 0001's own reader is linked again, and the build refuses a marker that upstream already defines.
- The app reopens its services when an accept loop ends.

Codex rounds 3 and 4 (REVIEWS.md R-013, R-014) found the C API's server lifecycle gaps and one regression of my
own in each round:
- **App (928a1361):** a late listener of a failed open attempt is now dropped.
- **Go (bf2e216e, 66d3f468):** one start gate covers every call that can start the server. `TsnetClose` closes the
  gate, waits for calls inside it and never starts a server itself. `TsnetUp` waits with a context that close
  cancels. `lastErr` is guarded, and a listen whose `socketpair` fails closes its tsnet listener.

**Round 5 (R-015): R-009 resolved; the ownership patches are safe to ship behind the off-by-default option,
pending physical-device and real-tailnet QA.** One C-only limitation remains: a blocking log fd that the caller
never drains can deadlock close. The apps never set a log fd.

Final evidence on #375 66d3f468:
- 29 patch tests pass.
- `TestGetRemoteAddr` passed 10/10 in the script and 100/100 in a separate run, on each of v2, v3, v4 and v5.
- The race detector is clean.
- 16 of 16 mutations each fail their own test (`s5/r009/mutate-v5.log`).
- `verify-framework.sh` passes on the rebuilt framework, and packaging passes 32/32.
- Swift `IntegratedTailnetTests` pass 29/29.

CI: CI-RESULTS.md session 5.

**App relay fix (283608c8, a77e72ef; REVIEWS.md R-016).** CI on 66d3f468 failed one relay test: the app could see
EOF while the peer record still named the tailnet peer. The cause is a session 3 ordering bug, not a flake. The
record is now removed under the relay lock before either socket is shut down. A deterministic test holds that
step open. Codex found no blocking issue. One pre-existing, fail-closed race stays open for the owner: an app that
accepts before the bridge publishes the record refuses that connection.

Not verified: a real tailnet, a physical iPhone or iPad, and macOS 12/13 hosts.
