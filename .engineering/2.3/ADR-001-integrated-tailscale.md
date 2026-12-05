# ADR-001: Optional integrated Tailscale node (TS-01)

Status: **proposed** (2026-12-05). Design only. No code or dependency has been added. Building it needs
the owner's go-ahead on the open decisions below. Research and upstream issues: TAILSCALE.md.

## Context

Remote today means the system Tailscale app on both devices. The Mac reads it with
`tailscale status --json` (`Mac/TailscaleDiscovery.swift`), and addresses travel as routing hints
(`remoteEndpoints`) bound to an admitted peer's pin. Users without the system app, and iOS users
who don't want a system VPN, can't use Remote. libtailscale/TailscaleKit (BSD-3-Clause) embeds a
userspace tsnet node in the app with Tailscale's own interactive login.

## Decision

1. **Off by default.** A setting ("Connect through Tailscale inside MeowDisplay"). The default
   starts no node, sends no network traffic and shows no prompt. Existing system-Tailscale and
   manual paths stay as they are.
2. **Module boundary.** A `TailnetNode` protocol in Shared:
   `start(stateDirectory:) async throws`, `loginURL: AsyncStream<URL>` (opened only on the user's
   tap and never logged), `addresses`, `dial(host:port:) async throws -> FileDescriptor`,
   `listen(port:) -> AsyncStream<(FileDescriptor, remoteAddress)>`, and `close()`. Behind it sits a
   `LibTailscaleNode` adapter in its own target, behind a build flag that is off by default, and a
   `FakeTailnetNode` (socketpairs) for host tests. No app code imports TailscaleKit directly.
3. **Transport bridge.** Each tsnet fd goes through a byte splice to a one-shot `127.0.0.1` listener.
   This is the `Mac/USBTLSBridge.swift` pattern, so the existing `NWConnection`/`NWListener` and
   `TLSConfigurator` paths run unchanged over it. TLS identity pinning, pairing and input consent
   stay end to end, and the splice sees only ciphertext. TCP only at first. QUIC over tsnet UDP is a
   later step. Outbound dials may use `NWParameters` SOCKS5 through `tailscale_loopback` where the
   OS has it (macOS 14+, iOS 17+). The splice is the general path.
4. **Trust.** Being on the tailnet grants nothing. An embedded-node peer goes through the same knock,
   mutual-TLS pin check, pairing code and input authorization as any other route. The knock
   handler's "observed source host" must be the tsnet remote address
   (`tailscale_getremoteaddr`), never the relay's 127.0.0.1. Per-host limits key on the tsnet
   remote address. The relay has its own connection bound.
5. **Identity and secrets.** Interactive login only. No auth keys, no OAuth client and no shared
   secret ship in the app. Node state lives in the app's container (Keychain-protected where the
   platform offers it). Logging out deletes it. Auth URLs, node keys and state are never logged.
6. **Supply chain.** libtailscale is pinned by commit and built by us from source with a checked-in
   script that verifies the Go toolchain checksum, so nothing is downloaded at build time in CI. The
   built xcframework carries a PrivacyInfo.xcprivacy in each slice (upstream #20992). Updates track
   tailscale.com security releases (upstream #21878).
7. **Platforms.** First the Mac sender (macOS 14) and the iOS receiver (iOS 16.4: splice only). Not
   the Mac Receiver (macOS 12) or Android (frozen) in 2.3. Mixed setups (embedded on one side,
   system Tailscale on the other) work at the IP level in one tailnet.

## Upstream workarounds built into the adapter

`close()` instead of `down()` (#21005). A bounded `up()` that drops the handle on timeout (#21167).
A long-poll IPN bus session (#21220). Accepted fds closed by us (#21934).

## Consequences

- Adds a Go-built static library (tens of MB) and a build step. The binary-size and App Review
  impact are decided before any release (the owner's gate).
- The Network Extension entitlement is not needed: tsnet is userspace. No new entitlement is
  requested.
- Test plan: host tests with `FakeTailnetNode` for the splice, observed-host plumbing, the per-host
  bound and "tailnet membership grants nothing" (an unpaired peer over the fake node is refused
  exactly like a LAN one). A real tailnet is tested only with the owner's account and consent.

## Open decisions (owner)

1. Ship the embedded node in 2.3 at all, or only land the boundary and the fake behind the flag.
2. Accept the binary-size cost and building Go in the release pipeline.
3. Which tailnet and account may be used for a manual end-to-end check.
