# Integrated Tailscale: research notes (TS-01)

Status: research in progress. No code or dependency has been added. Sources were read on 2026-12-05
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
- Not decided. The next step is to read Shared/ transport code (QUICTransportProtocol,
  TransportProtocolSelection, Mac TailscaleDiscovery, the iOS Remote Access paths) before any design.

## Constraints carried from the brief

- Off by default, with no Tailscale activity, prompts or connections unless enabled. Existing manual
  Tailscale/VPN paths stay. Being on the same tailnet never grants trust or input. No real enrollment
  without the owner's consent. Pin by commit with checksums, and never download binaries at build time.
