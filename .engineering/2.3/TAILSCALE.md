# Integrated Tailscale: research notes (TS-01)

Status: research and code reading done; design not started. No code or dependency has been added. Sources were read on 2026-12-05
through the GitHub API.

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
