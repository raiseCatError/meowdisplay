# Pins for MeowTailnet.framework (integrated Tailscale, ADR-003). Sourced by
# build-libtailscale.sh, which builds from them, and verify-framework.sh, which checks that a built
# or cached framework's BUILD-INFO.txt records exactly these. Change them together, after reading
# the upstream changes; the CI cache key covers this file.
# shellcheck shell=bash disable=SC2034
GO_VERSION=1.27.4
GO_SHA256=91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4
LIBTAILSCALE_REPO=https://github.com/tailscale/libtailscale.git
LIBTAILSCALE_COMMIT=da5e102031f151a30e3534766ac23a903cc6f79d
# name=sha256. 0001: tailscale/libtailscale#69 (cleanup keyed by a reused fd number, R-007 A2)
# and #76 (descriptor lost or leaked on a split accept record, R-007 A7), both open upstream on
# 2026-12-06; drop it when the pin includes both. 0002: listener teardown when C reused its
# number (R-008). 0003 (R-009): the accept loop keeps each connection's descriptor until C has
# received it, matched by a sequence number in the accept record (Darwin's unp_gc flushed
# connections held only by the message in transit: C read EOF from a live connection); the
# listener socket is closed only by its last user and no send holds a lock, so a shutdown
# (TsnetClose's, or after a record that could not be read whole) wakes a blocked send; a receive
# under way keeps the in-flight copies until it ends; one accept reads at a time, and none after a
# damaged record; a closed server publishes no new listener and starts nothing (every call that
# can start it passes a gate that TsnetClose closes and waits for, and TsnetClose cancels TsnetUp);
# lastErr is guarded. Not filed upstream yet.
# 0004: the node's own sockets follow the system's routes (netns off, as tailscaled does with
# userspace networking). Pinned to the physical interface, they bypassed another VPN, and one that
# refuses traffic outside its tunnel (Cloudflare WARP) refused every control and DERP connection:
# the node never started (QA build 9000117, 2026-12-15). Not filed upstream yet.
# 0005: TsnetDial waits at most 10 s instead of with no deadline. A dial to a peer the netmap still
# lists but that no longer answers waited 127 s (gVisor's SYN schedule) and held one of the apps' 8
# dial slots (2.3 audit A-02). The context covers only the connecting. Not filed upstream yet.
PATCHES=(
  0001-fd-ownership.patch=bb49bbb9c8e639fe48c0035b58a036d2aafc288a41c18f36a187b192fc49256b
  0002-listener-cleanup.patch=dada75d620984fbb2913c532b4dea669471e04f693d829e1d334df77d820642f
  0003-accept-in-flight.patch=3fd48b379a6929e0944e968a8db44642ae738dd6687993c73685ebaedc8642a8
  0004-follow-system-routes.patch=a59c4a5f7cbe2dd3842b6639a2685d6c204cd0585bf7662285f9b544fab3a6df
  0005-bounded-dial.patch=b6f541fc01b69b06b59d4916f96c1939cf78a96c083a18c1821498151731d278
)
# A function each patch adds, by its Go symbol: verify-framework.sh finds every one in every slice,
# so a build that recorded a patch it did not apply fails there. build-libtailscale.sh refuses a
# marker that the pinned source already defines.
PATCH_SYMBOLS=(
  0001-fd-ownership.patch=main.recvAcceptRecord
  0002-listener-cleanup.patch='main.(*listener).cleanup'
  0003-accept-in-flight.patch='main.(*listener).sendConn'
  0004-follow-system-routes.patch=main.followSystemRoutes
  0005-bounded-dial.patch=main.dialContext
)
# The oldest systems the framework runs on: Go 1.27 needs macOS 13; the iOS apps need 16.4.
MACOS_TARGET=13.0   # the Go 1.27 floor; the sender needs 14.0, the Mac receiver 12.0 (gated at run time)
IOS_TARGET=16.4
OMIT=(
  logtail                     # no log upload to Tailscale (privacy)
  ssh taildrop drive webclient serve aws kube tap capture c2n clientupdate systray tpm synology
  bird appconnectors advertiseexitnode advertiseroutes relayserver portlist netlog posture
  qrcodes completion completion_scripts doctor dbus networkmanager resolved iptables sdnotify
  syslog desktop_sessions flashappliance cloud identityfederation oauthkey acme androidbin
  androiddns linuxdnsfight osrouter tundevstats gro debugportmapper webbrowser wakeonlan
)
