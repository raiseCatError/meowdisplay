# Integrated Tailscale: owner QA checklist (real tailnet, physical devices)

Needs the owner: a real tailnet account and physical devices. Not authorized for the mission. Use a build
from #375 that `tailnet-apps` verified (the framework embedded, `verify-app-bundle.sh present` passed).
Record for each item: date, build (commit, version), devices and OS versions, network, pass/fail, notes.

## Before turning it on

1. Fresh install. The option is off. Settings shows the integrated Tailscale section only on builds that embed
   the framework.
2. With the option off, confirm nothing happens: no Tailscale login prompt, no `Tailnet` folder under the
   app's Application Support, no Tailscale lines in Console for the app's process, MeowTailnet not loaded
   (Activity Monitor > Open Files and Ports, or `lsof -p PID | grep MeowTailnet`).
3. The manual Tailscale route (the system Tailscale app, 100.x address) still works as before.

## Enrollment

4. Turn the option on, on the Mac sender. The login URL opens in the browser; sign in to the test tailnet.
   The node appears in the admin console under the expected name. Note how long the node takes to come up.
5. Same on the iPhone/iPad receiver and the Mac receiver (macOS 13 or later; on macOS 12 the option must be
   unavailable with an explanation).
6. Quit and relaunch each app: the node comes back without a new login. Device storage: the Tailnet state is
   excluded from backups (check the folder's `com.apple.metadata:com_apple_backup_excludeItem`).

## Trust (must never be weakened)

7. A tailnet peer that was never paired cannot see the screen or send input. It gets the normal pairing
   flow, and the Mac owner must approve.
8. A paired receiver on the tailnet still needs Allow Input before any input reaches the Mac.
9. Revoke the receiver's pairing on the Mac: its tailnet connection is refused although it is still on the
   tailnet.
10. Remove the device from the tailnet in the admin console (or expire its key): the app shows the node as
    logged out or expired and does not silently fall back to another route that the policy forbids.

## Connections

11. Mirror and Extend over the integrated route (TCP), with the devices on different networks (for example
    the phone on cellular). Record resolution, frame rate, latency feel, and whether the path is direct or
    DERP-relayed (admin console or `tailscale ping`).
12. Remote knock (receiver asks the Mac to connect) works over the integrated route.
13. The connection survives a network change on the receiver (Wi-Fi to cellular) or reconnects within
    the normal reconnect time.
14. Turn the option off while connected: the session over the tailnet ends cleanly, LAN and manual routes
    keep working, and the node stops (it disappears as offline in the admin console).
15. Turn it on and off quickly several times, and sign out while a connection is starting: no crash, no
    stuck "connecting" state.

## Resource use

16. With the option on and idle for 10 minutes: memory and CPU of each app (Activity Monitor / Xcode
    gauges). Compare with the option off. The host-measured cost of loading the framework is +5.1 MiB and
    7 threads on Apple silicon (SESSION-4-LOG.md); the running node will cost more.
17. Battery on the iPhone over 30 minutes of streaming via the tailnet compared to LAN.

## Diagnostics and privacy

18. Exported diagnostics contain no auth keys, login URLs, node keys or tailnet addresses of other devices.
19. No log upload: with a network monitor (Little Snitch or similar), the app does not contact
    `log.tailscale.com`.
