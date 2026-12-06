# ADR-002: TailnetNode boundary, loopback bridge and libtailscale adapter (session 2)

Status: **implemented on `feature/23-embedded-tailscale`, not linked into any app** (2026-12-06). Refines ADR-001
decisions 2, 3 and 5 with what was built and measured. Shipping it stays the owner's decision (ADR-001 open
decisions 1 to 3).

## What exists

| Piece | Where | In the apps? | Verified by |
| --- | --- | --- | --- |
| Pinned build | `scripts/tailscale/build-libtailscale.sh` (+ `overlay/meow_quiet_logs.go`) | no | runs; three slices link; BUILD-INFO pins |
| `TailnetNode` protocol, `TailnetNodeState`, `TailnetConnection`, `TailnetStateDirectory` | `Shared/TailnetNode.swift` | compiled (all of Shared is), never called | host tests |
| `TailnetLoopbackBridge`, `TailnetFDRelay` | `Shared/TailnetRelay.swift` | compiled, never called | 11 host tests (`TailnetRelayTests`), 2 mutations caught |
| `LibTailscaleNode` (the adapter) | `TailnetEmbedded/LibTailscaleNode.swift` | **no** (no target) | `scripts/tailscale/interop.sh`: two real nodes, local test control |
| Local test control plane | `scripts/tailscale/interop/control` (Tailscale's `testcontrol` + local DERP/STUN) | no | the interop run |

## Decisions

1. **Connections are file descriptors.** libtailscale hands out socketpair ends. The bridge joins them to the app's
   existing Network.framework paths over 127.0.0.1, exactly as `USBTLSBridge` does for usbmux: inbound
   (`deliverInbound`) connects to the app's own listener; outbound (`exposeOutbound`) is a one-shot loopback port
   for the app's `NWConnection`. TLS, pinning and the MEOW protocol run unchanged on top; the bridge carries
   ciphertext only and makes no trust decision.
2. **The source of a bridged connection is the tailnet peer, never 127.0.0.1.** The bridge records the tailnet
   address behind each loopback source port before it relays a byte, and removes it when that relay ends (a token
   guards against an immediately reused port). `tailnetPeer(forLoopbackSourcePort:)` returns nil for a source it
   did not make. Wiring this into `handleRemoteConnectRequest`'s "observed source" and the per-host limits is
   the app-integration step (not done).
3. **Bounded.** At most 16 relays per bridge (`maxRelays`); past that a connection is refused and closed. Two
   threads per relay with blocking I/O; descriptors are closed only after both threads end, so a number is never
   reused under a live thread (the class of bug in upstream #21934). `SO_NOSIGPIPE` on every relayed descriptor.
4. **State.** `<Application Support>/MeowDisplay/Tailnet/<name>`, mode 0700, excluded from backup, iOS file
   protection `completeUntilFirstUserAuthentication` (the node can reconnect after the first unlock). It holds
   the node key (`tailscaled.state`). Keychain storage would need a Go-side `ipn.StateStore`, which the C API does
   not expose: recorded as an open hardening item, not done.
5. **Login.** Interactive only; no auth key, OAuth client or secret in the app. The adapter reads the login URL
   from the node's status (`tailscale_status_json`) and returns it as `.needsLogin(URL)` for the UI to open on
   the person's tap. tsnet otherwise prints that URL with Go's `log.Printf` every 5 s (`UserLogf` is not settable
   through the C API). The build adds one file through `go build -overlay` that discards Go's standard logger,
   and `tailscale_set_logfd(-1)` drops the backend log. The interop check holds the login open 6 s and fails if
   `/auth/` appears in the output: it failed before the overlay (1 line) and passes after (0 lines on stderr).
6. **Lifecycle.** `start()` uses `tailscale_start` and polls status with its own deadline (never the blocking
   `tailscale_up`, #21167); `close()` keeps the state (the next start reconnects without a login); `logout()`
   asks the control server to log the node out through the node's LocalAPI, closes it and deletes the state.
   `down()` is never used (#21005).
7. **Not in the apps until the owner decides.** The adapter is outside every target; nothing references
   `TailnetNode` at run time. Linking it needs: the xcframework and PrivacyInfo (#20992), an x86_64 Mac slice or
   an Apple-silicon-only gate, a setting (off by default), the observed-source and per-host wiring, discovery
   (advertising the node's addresses through `remoteEndpoints`), and the owner's choice of tailnet for a manual
   end-to-end check.

## Interop result (2026-12-06, local test control, this Mac)

Two nodes, "meow-mac" and "meow-receiver", in one process: both needed a login, both reached Running after the
login was finished (`100.64.0.1`, `100.64.0.2`); the receiver's port 9001 through its node into an ordinary
`NWListener`, dialed from the Mac's node through an ordinary `NWConnection`; bytes round-trip (first round trip
6 ms); the receiver's bridge names `100.64.0.1` as the peer; 32 MiB echoed intact at 37 MiB/s each way (both
nodes' userspace WireGuard on one Mac); the Mac's node closed and reconnected from its saved state without a
login in about 0.3 s, same address, and reached the receiver again; logout deleted the state and the next start
needed a login. RSS with two running nodes: about 40 MB (8.5 before). The whole check takes about 70 s with
warm caches.

## Review R-007 (fixed in a30417af)

Codex found descriptor-lifetime, lifecycle-race and peer-record-timing bugs in the first version; all in our
code are fixed and re-verified (relay tests, interop). Two are in libtailscale itself and **block shipping**:
accepted-connection cleanup keyed by a descriptor number libtailscale already closed (a reused number skips
cleanup of an earlier connection), and a partial `recvmsg` that can leak a received descriptor. Both need a
patch to the pinned commit (the build overlay can carry it) or an upstream fix.

## Not verified

- A real tailnet, Tailscale's own control server and DERP, NAT traversal between two machines, and iOS
  background behavior: need the owner's account and devices (ADR-001 open decision 3).
- That `logout` expires the key server-side on Tailscale's control (the test control accepted the request; the
  real one was not contacted).
- iOS: the adapter compiles only through the interop build on macOS; the iOS slices link a C probe, but no Swift
  adapter has run on iOS.
