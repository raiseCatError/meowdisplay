# Session 8: Multiple Tailscale accounts for Built-In Tailscale (feasibility)

Status: design only. Nothing is implemented. Recommended for 2.4, not 2.3.

## What exists today (feature/23-embedded-tailscale)

- There is one embedded node (`IntegratedTailnet`, `LibTailscaleNode`).
- Its state is in `<Application Support>/MeowDisplay/Tailnet/node` (`TailnetStateDirectory.standard(name:)`).
- The directory is private to the app, protected at rest, and excluded from backup.
- `standard(name:)` already accepts a name, so a second state directory needs no new storage mechanism.
- Sign Out calls `logout()`. The node tells the control server it is leaving, and then its state is erased.
- The independently installed Tailscale app is never touched.
- Pairing trust (`TrustStore` pins) is per device and independent of the tailnet.
- Shared addresses (`AutomaticRemoteEndpointStore`) are keyed by peer and pin, not by tailnet.

## Recommended design

1. **Profiles as separate state directories:** `Tailnet/<profile-id>`, one per account.
   - Use opaque random IDs, not names derived from the email.
   - A small index file records each profile's masked display name and tailnet name.
2. **One active node at a time.**
   - Switching closes the current node and keeps its state (`close()`, not `logout()`), then starts the other.
   - No second node runs at the same time. Each node costs a netstack, magicsock, DERP connections and battery.
   - The owner asked for no simultaneous nodes without separate justification.
3. **Trust never moves between identities.**
   - Pairing is unchanged by a switch.
   - An address learned in tailnet A is offered only while A is active. Tag each `AutomaticRemoteEndpointStore` entry with the tailnet it arrived through: an additive field, in the same way the `node` list was added in Session 8.
   - Saved addresses keep working unchanged: they are typed by the person.
4. **Per-profile actions:** Sign Out (logout that profile and erase its directory), Switch and Remove, each with a masked account and a confirmation.
5. **Switching drops the live session.** Remote connections through the old tailnet end, and the UI must say so before switching.

## Open questions (verify before building)

- Whether libtailscale's tsnet tolerates `close()` then `start()` on another state directory in the same process without leaking listeners or goroutines. This needs a soak test in the Session 6 harness (`tools/s8-latency` reuses it).
- Whether the hostname should differ per profile. Same-named devices in two tailnets are harmless, but confusing in admin consoles.
- Remote Access UI: whether to show which tailnet each shared address came from.

## Not proposed

- No account sync, no cloud directory, no automatic switching by network, no transfer of pairing between profiles.
