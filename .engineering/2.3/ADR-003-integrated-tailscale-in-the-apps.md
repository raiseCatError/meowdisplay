# ADR-003: Integrated Tailscale in the apps (session 3)

Status: **implemented on `feature/23-embedded-tailscale`** (2026-12-06, 2f05ab38, draft PR #375), behind an option that is off by
default and shown only by builds that embed `MeowTailnet.framework`. Builds without the framework,
including every current CI and release build, behave exactly as before. Shipping it is still the owner's
decision (ADR-001 open decisions 1 to 3). Builds on ADR-001 (why) and ADR-002 (node boundary, bridge).

## Decisions

1. **Loaded, not linked.** libtailscale is wrapped in `MeowTailnet.framework`: a dynamic framework built from
   the c-archive with `-all_load`, exporting only `_tailscale_*`. Go 1.27 has no c-shared for iOS. The apps
   embed it (`scripts/tailscale/embed-framework.sh`, a post-build phase, a no-op without
   `build/tailscale/MeowTailnet.xcframework`) and `TailnetLibrary` `dlopen`s the bundle's own copy only when
   the person turns the option on. With the option off, no Go runtime, thread, socket or state directory
   exists. Verified: the interop binary does not link it (`otool -L`), and `TailnetLibrary.isLoaded` is false
   until it is turned on.
2. **macOS 13 floor for this feature only.** The Go 1.27 linker stamps macOS 13.0. The Mac Receiver keeps
   macOS 12: there the option says it needs macOS 13 and nothing is loaded. Intel Macs keep working (the macOS
   slice is arm64 + x86_64).
3. **Off by default, official login only.** `integratedTailscaleEnabled` (UserDefaults) is false until the
   person turns it on. Sign-in is Tailscale's own page, opened in the person's browser by a button; the URL
   is never shown or logged (it can enroll the node until finished). It must be HTTPS (plain HTTP only from
   a loopback test control server). No auth keys, OAuth secrets or custom control server. Device approval
   (`NeedsMachineAuth`) is its own state. Sign Out logs the running node out (so it leaves the tailnet's
   list) and erases its state; turning the option off only stops the node and keeps the login.
4. **A route, never a trust mode.** Only MeowDisplay's own connections use the node; the device's VPN,
   routes and DNS are untouched. A dial goes through the node only when the running node lists the host as
   a peer (`IntegratedTailnet.routes(host:)`); LAN, AWDL, USB, Bonjour, a Tailscale app's VPN and the
   internet are dialed as before. Once a dial chose the node it never falls back to another path: a node
   that stopped or lost the peer fails the dial (R-008). Mixed setups: when a host is a peer of the integrated node it goes through
   the node even if a Tailscale app is also running (correct even when the two are in different tailnets;
   the pin decides identity either way).
5. **Connections reach the existing listeners through the loopback bridge** (ADR-002). Services: the Mac
   offers the knock (9003), remote pairing (9004) and its own receiver role's media (9001); receivers offer
   media (9001). A connection is handed to 127.0.0.1:port only while MeowDisplay's own listener holds that
   port (`TailnetServing`, set by the listeners' state handlers); otherwise it is refused before any
   connect, so another process that holds the port (display role off, Pair over Remote closed) is never
   reachable from the tailnet (R-008). Knock, pinned mutual TLS, pairing confirmation and input
   authorization are unchanged.
6. **The source of a relayed connection is its tailnet peer, never 127.0.0.1.** The knock's dial-back uses
   `TailnetRoute.dialBackHost`: a loopback source the bridge made maps to its tailnet address; any other
   loopback source gives no address. The bridge's record is keyed by the connection's source port and the
   app's port, and only 127.0.0.1 matches (never ::1). The receiver classifies a relayed connection as Remote (not USB), and
   cost evidence treats it as a tunnel with an unknown underlay (never an unmetered wire).
7. **TCP only through the node.** Auto and TCP use secure TCP through it; explicit QUIC says QUIC doesn't
   run through integrated Tailscale and does not silently become TCP. libtailscale's C API relays TCP
   streams as socketpair descriptors; carrying QUIC would need a UDP datagram path through the node
   (tsnet `ListenPacket`/`DialUDP`), which the C API does not expose. Recorded as a follow-up, not attempted.
8. **Bounded.** The bridge holds at most 16 relays and 4 inbound from any one tailnet device (all its
   addresses count together); past either a connection is refused and closed. At most 8 dials wait on the
   node. The app's pre-auth slots still apply behind it, shared with LAN peers.
9. **Discovery stays address-based.** The receiver's `remoteEndpoints` report adds the node's addresses, first (when
   automatic Remote Access is on), so a paired Mac learns them after one connection. The settings show the
   node's peers for reference; they never grant anything.
10. **Lifecycle is one queue.** A node's close or sign-out finishes before the next node starts (one state
   directory, never two adapters on it). Sign-out tells the person when Tailscale didn't confirm the
   logout (the state is erased either way).
11. **Configuration only from the app.** Every `TS_*` environment variable is removed before the framework
   loads (tsnet reads an auth key and control URL from the environment). libtailscale's error text never
   reaches the UI or logs.

## Verification

- Host tests (swiftc-built XCTest bundle): `TailnetRelayTests` 14, `IntegratedTailnetTests` 27 (controller with a
  fake node, routing helpers, classification, report, listener gate, lifecycle queue). Mutations caught:
  routing any host, closing before logout, and each R-008 fix reverted.
- Codex review R-008 (8 findings fixed, 1 by design); 7 mutations of the fixes caught.
- Interop (`scripts/tailscale/interop.sh`): two real nodes through the dlopen path with a local test control
  plane; sign-in, peers, relayed connections both ways, reconnect from saved state, logout. No account.
- Type-checks: the whole Mac app target (304 files, macOS 14); the Tailscale files with their dependencies for
  macOS 12, macOS 14 and iOS 16.4. libtailscale patch tests 13/13.
- Not verified here: a full Xcode build of the apps with the framework embedded, a real tailnet, a device.

## Open

- A listener's `.cancelled` callback arrives just after its socket closes; for the media and knock
  listeners `TailnetServing` clears in that callback (Pair over Remote clears synchronously).

- QUIC through the node (decision 7).
- The Go runtime stays loaded after the option is turned off (a dylib with a Go runtime cannot be unloaded);
  the node itself is closed. A relaunch clears it.
