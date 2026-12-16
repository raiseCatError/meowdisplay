# OpenDisplay Wire Protocol

**Protocol version (`pv`): 21** &nbsp;|&nbsp; Status: **normative** for `pv <= 21`

This document specifies the wire protocol spoken between an OpenDisplay
*sender* (the machine whose desktop is extended, the Mac app today) and an
OpenDisplay *receiver* (the device that shows the extra display, the
iPhone/iPad app today). It describes everything that crosses the socket and
nothing that happens on either side of it: display creation, capture,
encoding, decoding, rendering, and input injection are implementation
details of each end and are out of scope (see [Appendix B](#appendix-b-implementers-notes-non-normative)
for non-normative hints).

Two companion documents:

* [COMPATIBILITY.md](../COMPATIBILITY.md) is the policy for *evolving* this
  protocol: version negotiation rationale, the additive-by-default rule, and
  the two-phase procedure for breaking changes. This document describes the
  wire as it is; that one describes how it changes.
* [README.md](../../README.md) gives the product-level overview.

### Naming

The protocol is named the **OpenDisplay protocol** after the product. For
historical reasons the Bonjour service type is `_opensidecar._tcp` (the
project's original name) and it stays that way: renaming it would break
every deployed peer for zero functional gain. Do not read anything into the
mismatch.

### No support commitment

This specification exists so that independent implementations can
interoperate with the official apps and with each other. Publishing it is
**not** a commitment to ship official apps for other platforms, to keep
the protocol frozen, or to support third-party implementations. Issues
caused by third-party clients should be reported to those projects.

### Conventions

The key words MUST, MUST NOT, SHOULD, SHOULD NOT, and MAY are to be
interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).
Every requirement applies to `pv` 12 unless a different version is called
out. "The official apps" means the Mac sender and iOS receiver in this
repository; their behavior is cited as illustration, not as requirement,
unless marked normative.

---

## 1. Roles and transport

* The **receiver listens** on the pinned mutual-TLS 1.3 media port
  (`WireCrypto.tlsPort`) and advertises itself. **Production media, control
  and input sessions never run over plaintext**: LAN, Remote and USB all
  converge on that one pinned-mTLS listener. The former plaintext TCP 9000
  media listener (and the UDP cursor listener that hung off it) is removed;
  older plaintext-only senders simply fail to connect (no downgrade).
  Pairing (port 9002) is a separate bootstrap protocol.
* The **sender connects** to the receiver.

This role assignment is the most load-bearing decision in the protocol and
MUST be preserved: because the receiver is always the listening end, the
sender reaches it identically over WiFi (dial the discovered address) and
over USB (dial a tunneled port), and one code path serves both transports.

* The protocol runs over a **single pinned mutual-TLS 1.3 connection**.
  Video, control messages, cursor and telemetry all share it, in both
  directions. (The historical UDP cursor side channel, section 6.3, is
  removed.)
* The framing described below is the *inner* application stream; the
  historical `pv` 3 text describing "no TLS, no authentication" no longer
  applies to production. Implementations SHOULD
  disable Nagle's algorithm (TCP_NODELAY); input events are tiny packets and
  coalescing them reads as input lag.
* A receiver serves **one sender at a time**. When a new inbound connection
  arrives while one is active, the receiver MUST adopt the new connection
  and drop the old one (the official receiver cancels the old connection
  and resets its decoder state), with one exception: **make-before-break
  for another Mac.** While the current session is admitted (6.9), a
  connection whose certificate resolves to a *different* pinned peer does
  not replace it on arrival. The receiver sends it `hello`, reads only its
  `welcome`, `sessionInvite` and `sessionInviteCancel`, keeps it alive with
  `ping`, and answers its invitation as usual (`pending` while it asks the
  user). Only when that invitation is accepted does the new connection
  replace the session; declined, blocked, withdrawn, silent or unanswered,
  it is closed and the current session is untouched. If the current session
  ends first (not by this device's own disconnect), the waiting connection
  is judged as a new one. A pre-21 sender, which can't be asked, replaces
  the session only when its automatic invitation would be accepted.
  Reconnects from the same peer are never held. Senders need no change:
  they already wait for `accepted` before streaming.

## 2. Transport bindings

The core protocol is transport-agnostic beyond "a pinned mutual-TLS byte stream to the
receiver's media port". How the sender finds that port is a *binding*. Two
bindings exist today; ports to other platforms MAY define their own (for
example an Android receiver reachable over `adb reverse`) without touching
anything else in this document.

### 2.1 WiFi / LAN (Bonjour)

The receiver advertises a Bonjour (mDNS/DNS-SD) service:

* **Type:** `_opensidecar._tcp`
* **Name:** a human-readable, user-editable device name (defaults to the
  device's name). The name is display-only. It MUST NOT be used as a device
  identity: users rename devices, and two devices can share a name.
* **TXT record keys:**

| Key | Value | Since | Meaning |
|---|---|---|---|
| `id` | UUID string | pv 1 era | Stable per-install identity. MUST equal the `id` later sent in `hello`. Lets a sender recognize "same device, different transport/name". |
| `pv` | decimal integer as string, e.g. `"3"` | pv 2 | The receiver's protocol version. Absent means `pv` 1. Lets a sender evaluate compatibility before dialing. |

Senders MUST tolerate an absent TXT record and absent keys (pre-`pv` 2
receivers advertise neither).

At pv 11 this service resolves to TCP port 9001 and carries TLS 1.3. Both
peers present persistent self-signed P-256 certificates and verify the leaf
SubjectPublicKeyInfo against their stored peer pin. A failed handshake,
missing pin, or changed key is terminal and MUST NOT retry as plaintext.

An unpaired pv 11 receiver also advertises `_opendisplay-pair._tcp` on TCP
port 9002. It conveys discovery, not trust, and carries no secret.
The Mac sender advertises `_opendisplay-mac-pair._tcp` while running so the
receiver can present the product's primary "nearby Mac → Pair" flow. Both
pairing advertisements carry `id` and `pv` discovery metadata (and the
`pp` pairing-version hint), never a secret.

When several people are logged in to one Mac, each person's sender may opt
in to four more `_opendisplay-mac-pair._tcp` TXT keys so receivers can list
one Mac with its login sessions (additive, no `pv` change; see
[SAME_MAC_SESSIONS.md](../features/SAME_MAC_SESSIONS.md)): `hg` (16 lowercase hex
digits, the same on every session of one Mac), `hn` (the Mac's name), `sl`
(the session's chosen label, at most 32 characters) and `ss` (`a` while
that login session is on the console, `i` while it is switched out). Like
everything in TXT they are unauthenticated: receivers use them only to
arrange and label rows, MUST NOT let them affect pairing, pins, admission
or input, and MUST ignore all four when any is malformed or `id` is absent.

### 2.2 USB (Apple devices)

For iPhones/iPads on a cable, the sender dials through **usbmuxd**, the
device-multiplexing daemon that ships with macOS and is available on Linux
and Windows via [libimobiledevice](https://libimobiledevice.org). The
sender asks usbmuxd to `Connect` to the receiver's mTLS media port on the chosen device
(through a one-shot loopback bridge that only splices ciphertext);
after the `OK` result the usbmuxd socket becomes a transparent byte pipe
and the protocol proceeds exactly as over WiFi.

Bonjour plays no role on this path. The official receiver classifies a
connection arriving from loopback as "USB" purely for its stats display;
this has no protocol significance.

USB is only a route: the same pinned mutual TLS runs inside the usbmux pipe,
and there is no plaintext USB path. The Mac can also start pairing over the
cable, by dialing port 9002 through the same tunnel when a device without a
pin attaches. That is the ordinary pairing ceremony of section 2.3, SAS
comparison on both screens included; the cable is never treated as proof of
anything. There is no separate USB trust record. A USB `hello`
is held to exactly the same identity rule as any other route (section 6.9,
"Admission is per connection"): its `id` must be the peer the sender dialed
and its certificate must present that peer's current pin.

### 2.2a Android receivers

The official Android receiver uses binding 2.1 unchanged: the same Bonjour
service types and TXT keys (published through the platform's DNS-SD), the
same pinned mutual-TLS 1.3 media listener on TCP 9001 and pairing listener
on TCP 9002, and the same `_opendisplay-mac-pair._tcp` browse for its
"nearby Mac → Pair" flow. Its persistent identity is a P-256 key in the
Android Keystore; its pin is that key's SubjectPublicKeyInfo DER, compared
byte-for-byte exactly like every other pin. It sends `hello.device`
`"Android"`. It has no USB binding yet (section 2.2 is usbmuxd, which only
reaches Apple devices) and does not list `"quic"` in `transports` until it
has a QUIC listener, so senders reach it over TCP. A future USB binding
would tunnel the same pinned-mTLS port (for example `adb reverse`) and change
nothing above it.

Android also reaches a paired Mac that is not on the local network (Remote
Access), over TCP only, with the two bindings every receiver uses and nothing
new on the wire. **Knock:** the receiver opens a pinned mutual-TLS 1.3
connection to the Mac's `remoteRequestPort` (TCP 9003) at a saved address,
sends the one `remoteConnectRequest` frame of section 6.9 (`manual` only while
its user's own Connect is outstanding, `automatic` for its bounded recovery
after a lost remote session) and closes. The Mac decides, then dials the
receiver's TCP 9001 listener exactly as for a local request (Bonjour first,
then its saved hint, then the knock's source address). The receiver pins the
Mac's key, never the address, and treats a different key at the address as a
security failure, not a retry. **Pair over Remote:** the receiver dials the
Mac's remote pairing listener (TCP 9004, open for 180 s after the Mac user
starts Pair over Remote) and runs the same pairing ceremony as section 2.3 as
initiator: commit/reveal, six-digit code on both screens, confirmation on both.
Neither binding grants input, and an address is a hint saved per verified
peer ID. Android validates the typed address with the same rules as the Mac
(`fixtures/remote/endpoint-vectors.json`, which both test suites replay) and
frames the knock byte-for-byte as `fixtures/remote/knock-frame-vectors.json`
(both sides test it).

### 2.3 First pairing (pairing version 13)

The pairing listener (port 9002) is reachable by anyone on the network, so
before any code is shown the initiator commits to its hello:

1. The initiator sends `helloCommit`: the SHA-256 of its hello's canonical
   encoding under the domain `MeowDisplay-Pairing-HelloCommit-v13` (role,
   version, device ID, name, identity SPKI, ephemeral key, nonce, each
   length-prefixed), 32 bytes. It must arrive within 10 seconds of the
   connection; a responder holds only a few connections that haven't sent one
   (4 on Apple and Android) and closes the rest at once.
2. The responder admits at most one commitment at a time; three failed
   attempts in a row (a missing or mismatched reveal, or a code that was shown
   and then declined, timed out or aborted) cool its listener down for 30
   seconds. Only then does it send its own hello.
3. The initiator sends `helloReveal`, its hello, within 5 seconds. The
   responder checks it against the commitment; a mismatch ends the attempt.

Because the initiator is bound to its hello before it sees the responder's,
it can't search for hellos that produce a chosen SAS. The exchange then
continues as below. Both sides must speak exactly this version; there is no
downgrade.

Each side generates a fresh P-256 ECDH key and 32-byte nonce. Pairing hello
messages contain the protocol version, stable device ID, display name,
persistent TLS identity SPKI, ephemeral public key, and nonce. The canonical
transcript is role-ordered and length-prefixes every field.

Both sides compute P-256 ECDH and HKDF-SHA256 with the transcript hash as
salt and a protocol-specific domain. A separately domain-separated value is
reduced to a six-digit SAS, displayed as `123 456`. The SAS authenticates the
exchange; it is never a password or encryption key. After the users confirm
the match on both devices, each sends an HMAC-SHA256 confirmation under a
role-specific HKDF key. The peer pin is saved only after local acceptance and
a valid accepted peer confirmation.

Changing any identity, ephemeral key, nonce, role, name, ID, or version
changes the transcript and SAS. Existing peer IDs with different SPKIs are
never overwritten; recovery requires Forget Device. Messages use the normal
big-endian length framing, are limited to 64 KiB, and are invalid on the
media listener.

### 2.4 QUIC (`pv` 22, optional)

QUIC is an **additive second secure transport** on network routes (LAN,
AWDL, Remote). TCP (sections 2.1–2.3) stays fully supported and is always
what a peer without the QUIC capability uses; USB never uses QUIC. Route
(USB / LAN / AWDL / Remote) and protocol (TCP / QUIC) are orthogonal: the
sender first picks the route exactly as before, then TCP or QUIC inside it.

**Discovery and port.** A receiver whose QUIC listener is bound also
advertises `_meowdisp-q._udp` with the SAME instance name as its
`_opensidecar._tcp` service, on **UDP 9001** (`QUICTransport.udpPort`; TCP
and UDP port spaces are separate, so TCP 9001 is unchanged). Its TXT record
carries only `id`, `pv` and `qv` (the QUIC application framing version,
currently `1`). It is a reachability/capability **hint**: it never
establishes trust, is never persisted as capability, and never carries the
one-shot `cr` connect-request token (which stays on `_opensidecar._tcp`, so
one user action is handled once). A Remote Access endpoint hint reaches QUIC
at the same host and port number over UDP.

**Security.** QUIC's integrated TLS 1.3 is configured with exactly the TCP
rules: the same persistent self-signed identity on both ends, a client
certificate required by the listener, and the same leaf-SPKI verification
against the stored pins (`TLSConfigurator`). There is no QUIC-specific key,
pin or trust store, and no plaintext form. ALPN is fixed to
`meowdisplay-quic/1`; a peer without it fails the handshake. Session tickets
and resumption are disabled, so **no 0-RTT early data** can exist: no
MeowDisplay message is ever acted on before the full authenticated handshake
and, above it, the unchanged `hello` identity check and session admission
(section 6.9).

**Streams.** One QUIC connection per session carries exactly three
long-lived, reliable, **sender-opened bidirectional** streams:

| Channel | Byte | Direction of payload | Carries |
|---|---|---|---|
| Control | `0x01` | both | every JSON control message (hello/welcome, invitations, ping/pong, input, settings, `kf`, cursor, teardown) |
| Video | `0x02` | sender → receiver | Annex-B access units (section 5, unchanged) plus `videoState` / `streamCodecState`, which ride Video so they stay ordered with the frames they describe |
| Audio | `0x03` | sender → receiver | `0x01`-marked audio media frames (section 5A, unchanged) |

Every stream begins with an 8-byte preface; its channel comes ONLY from the
preface, never from QUIC stream IDs or open order:

```
0..3  "MEOW" (4D 45 4F 57)
4     QUIC application framing version (1)
5     channel (0x01 / 0x02 / 0x03)
6..7  flags, big-endian, 0 in v1
```

After the preface each stream uses the section 3 framing
(`[UInt32 BE length][payload]`). The receiver does not write a preface on
the Control stream's reverse direction. Receivers MUST reject (close the
QUIC connection): a bad magic, version or non-zero flags; an unknown
channel; a second stream for a channel; more than three streams; any
unidirectional stream (the receiver advertises a bidirectional stream limit
of four, because Apple's Network.framework uses QUIC stream 0 itself and the
sender's streams start at stream 4; only streams that actually open count
toward the three); a payload of the wrong kind for its channel; a
declared length of 0 or above the channel cap (Control and Audio 1 MiB,
Video 32 MiB — the raw 4:2:0 size of a 4096×4096 frame plus headroom,
larger than any legitimate access unit at the receivers' 4096-pixel decode
ceilings), checked before buffering; a stream that ends mid-frame; and any
Video access unit or Audio frame before the session is admitted. A sender
MUST treat a receiver-opened stream, or any byte the receiver writes on
Video/Audio, the same way. A receiver refuses QUIC connections beyond a
small live bound, closes one whose preface does not arrive within 5 s or
whose Control stream does not arrive within 10 s, and closes a QUIC
connection whenever the session lets go of its Control stream.

Application error codes (diagnostic; v1 records them in local logs and
cancels the connection, without putting them on the wire):
`0x100` invalidStreamPreface, `0x101` unsupportedTransportVersion, `0x102`
duplicateChannel, `0x103` unexpectedChannel, `0x104` sessionNotAdmitted,
`0x105` protocolViolation, `0x106` peerRevoked.

**Capability.** Both sides add `transports` (e.g. `["tcp","quic"]`) and `qv`
to `hello` (receiver) and `welcome` (sender) — inside the authenticated
session. A receiver lists `quic` only while its QUIC listener is bound. A
missing capability means TCP only; QUIC is never inferred from `pv`. The
Mac remembers only POSITIVE authenticated capability per peer; an
incompatible `qv` disables QUIC for that peer; an authenticated `hello` with
`pv` below 22 (the peer now runs a pre-QUIC build) clears it, while a pv 22+
peer that lists TCP only (listener momentarily unbound) keeps it; Forget
removes it.

**Selection (sender, per device: Auto / QUIC / TCP, default Auto).**

* *TCP*: always TCP.
* *QUIC*: QUIC when this peer is known to support it; otherwise the session
  reports QUIC as unavailable — it never silently uses TCP.
* *Auto*: TCP when QUIC is unsupported (no authenticated capability; on a
  local route a compatible Bonjour hint may justify an attempt, on Remote
  only an authenticated capability does) or a QUIC cooldown is active;
  otherwise QUIC. Whichever protocol first completes the authenticated
  `hello` is kept for the rest of the logical session — no periodic
  re-challenge, no metric-driven switching.
* A dial the platform reports as merely *waiting* (Network.framework's
  `.waiting`, e.g. `ENETDOWN` while a path comes up) is not a failure: it
  is left to become ready, bounded by the same 8 s application-handshake
  timeout. Only the platform's *failed* state ends the dial.
* Only an ordinary **reachability** failure (no answer within 8 s of dialing,
  ICMP-refused, unreachable network/host, DNS) lets Auto fall back to secure
  TCP; it then starts a 10-minute in-memory cooldown for that peer and route
  kind and stays on TCP for the rest of the logical session. A **security**
  failure (any TLS failure: pin mismatch, certificate, missing client
  certificate, ALPN) or an authenticated **protocol violation** ends the
  attempt with a trust/protocol error and NEVER falls back. An ambiguous
  error retries QUIC rather than switching.
* A live QUIC session that is lost gets exactly one QUIC recovery dial;
  if that dial then fails for reachability, Auto falls back as above.
* Changing the setting on a live session: explicit TCP/QUIC migrate through
  the ordinary transport swap (section 9) only when the protocol differs;
  Auto keeps the current protocol until the next reconnect or route change.

**Migration.** TCP and QUIC connections are never mutated into each other.
A protocol change is the same hot transport swap as a route change: held
input is cancelled, the old connection's authority invalidated, a new
connection is authenticated, says `hello` and is admitted again; no input
grant carries over; video resyncs with a keyframe and audio starts a new
generation. There is no make-before-break.

## 3. Framing

Every message in **both directions** is length-prefixed:

```
[4-byte payload length, unsigned, big-endian][payload]
```

* The length counts the payload only, not the 4 header bytes.
* A frame is either a **video frame** (section 5) or a **control message**
  (section 6), distinguished as described in section 4.
* **Receiver to sender**, the payload MUST be `1` to `2^20 - 1` bytes. The
  official sender treats a length of 0 or `>= 2^20` as a protocol error and
  stops reading control messages on that connection.
* **Sender to receiver**, the payload MUST be under `32 MiB`
  (`2^25` bytes). The official receivers end the connection when a frame
  declares more, before buffering any of it. Control messages are further
  constrained by the demux rule below, and video frames SHOULD stay in the
  low megabytes (a keyframe of a large panel).
* TCP gives no message boundaries: receivers of either role MUST buffer and
  reassemble; a frame MAY arrive split across many socket reads or packed
  together with others in one read.

## 4. Channel demux (deprecated heuristic)

All receiver-to-sender frames are JSON control messages, so the sender
needs no demux.

Sender-to-receiver frames carry both H.264 video and JSON control messages
on the same connection. At `pv <= 3` the receiver distinguishes them
**heuristically**. A frame is a JSON control message if and only if all
three hold:

1. payload length `< 32768` bytes, and
2. the first byte is `{` (0x7B), and
3. the payload contains no NUL byte (0x00).

Anything else is a video frame. This works because Annex B start codes
(`00 00 00 01`) guarantee NUL bytes in every video frame, including video
frames that *begin* with `{` (the telemetry prefix, section 5.1).

Consequences that are **normative for senders**:

* A sender MUST NOT emit a control message that is 32768 bytes or longer,
  starts with anything but `{`, or contains a NUL byte. The largest
  official control message, the base64 cursor sprite (`cursorImg`), caps
  its PNG at 24000 bytes precisely to stay under this limit after base64
  expansion. A longer message goes in parts to a receiver that reassembles
  them (section 6.14), never as one frame.
* A sender MUST NOT emit a video frame that satisfies the JSON test (this
  cannot happen with well-formed Annex B payloads).

**Deprecation.** This heuristic is a design debt, not a feature. It is
specified here so that `pv <= 4` implementations agree on it, and it is
**expected to be replaced by a typed frame header in a future `pv`** (a
discriminator between the length prefix and the payload). The change will
follow the two-phase procedure in COMPATIBILITY.md section 6: a release
that understands both framings, then, after adoption, a release that
requires the new one. Implementers SHOULD isolate the demux decision in
their code so the swap is cheap, and MUST NOT build features that depend on
the heuristic's edge cases (for example, deliberately sending binary
control data to route it to the video path).

## 5. Video

The video stream is **H.264 Annex B**, one *access unit* (one encoded
picture) per wire frame. A receiver that advertises it may instead be sent
**HEVC (H.265) Main 8-bit**, framed the same way (section 5.4).

### 5.1 Frame layout

```
[optional telemetry prefix: JSON, no start codes]
[00 00 00 01][NALU] [00 00 00 01][NALU] ...
```

* **Telemetry prefix.** Everything before the first start code, if
  anything, is a JSON object stamped by the sender:
  `{"cap":<ms>,"snd":<ms>}` where `cap` is the capture timestamp and `snd`
  the send timestamp, both milliseconds since the Unix epoch on the
  sender's clock. Receivers MUST tolerate its absence and MUST ignore
  unknown fields; it exists only for latency measurement (combined with the
  clock offset from section 8.1). Senders SHOULD include it.
* **Start codes are always 4 bytes** (`00 00 00 01`). Senders MUST NOT emit
  3-byte start codes; receivers MAY therefore split on the 4-byte pattern
  only. (A receiver that also handles 3-byte codes works today by accident;
  do not rely on it in either direction.)
* **Keyframes carry their parameter sets.** Every IDR frame MUST be
  prefixed with the current SPS and PPS NALUs. Non-keyframes carry only
  slice data (plus optional SEI, which receivers MAY skip).
* All slices of one picture MUST travel in one wire frame; receivers SHOULD
  decode each wire frame as one sample.
* **No presentation timestamps** cross the wire. The stream is low-latency
  (no B-frames in the official sender); receivers display frames in arrival
  order, as fast as they arrive.

### 5.2 Stream changes

The encoded video size is chosen by the sender and MAY differ from the
panel size announced in `hello` (the official sender offers reduced-scale
quality presets). Receivers MUST take the video dimensions from the SPS,
never from `hello`.

When the stream changes size (device rotation, quality change), the sender
simply starts sending frames with new SPS/PPS. Receivers MUST detect the
parameter-set change, rebuild their decoder, and discard buffered frames
from the old format.

### 5.3 Keyframe recovery

A receiver that cannot decode (it joined mid-GOP, lost its decoder, or
resumed from background) requests a keyframe with the `kf` control message
(section 6.1). The sender MUST respond by making the next transmitted frame
an IDR (with SPS/PPS, per 5.1). Senders SHOULD also send an IDR unprompted
whenever a connection is (re)established, including replaying the last
captured frame if the screen is static and the capturer produces nothing.

### 5.4 HEVC (`hello.codecs`, `streamCodecState`, `pv` 19)

HEVC is optional and additive; H.264 stays the universal baseline.

* **Capability.** A receiver lists the codecs it can decode in hardware as
  `hello.codecs` (array of strings): always `"h264"`, plus `"hevc"` only when
  a hardware HEVC decoder exists. The field itself is the capability signal:
  a receiver that omits it is H.264-only whatever its `pv`, and a sender
  MUST NOT send it HEVC.
* **Choice.** The sender alone picks the codec, from its user's preference
  (Auto, H.264 or HEVC) and both sides' hardware support. Auto uses H.264
  unless H.264 would have to reduce the requested stream and HEVC is
  supported on both sides. The decode ceiling (section 6.5) applies to both
  codecs.
* **Announcement.** `{"type":"streamCodecState","codec":"h264"|"hevc","reason":<string>}`
  (sender -> receiver) names the codec of the frames that follow. It is sent
  whenever the encoder is (re)built and again after every `hello`, only to a
  receiver that sent `codecs`. It travels on the channel that carries video
  frames (on QUIC, the Video stream — section 2.4) so it stays ordered with
  them. `reason` is diagnostic text; receivers MUST NOT branch on it, and
  MUST ignore a `codec` they do not know.
* **Framing.** HEVC access units follow 5.1 with HEVC NAL headers: the NAL
  type is `(byte0 >> 1) & 0x3F`, and every IDR is prefixed with the current
  VPS, SPS and PPS. On a codec change the receiver drops its parameter sets
  and decoder state and waits for the new codec's keyframe.
* **Fallback.** The sender may switch an HEVC stream back to H.264 at any
  time — when the HEVC encoder cannot be created or produces no frames, or
  when a later `hello` no longer lists `"hevc"` — announcing it with
  `streamCodecState` before the first H.264 frame.

## 5A. Mac system audio (`pv` 12)

A copy of the sender's system audio — never a reroute of its physical
output, and never a third-party virtual audio device — carried as AAC-LC
alongside the video stream. There is no legacy fallback (like `keyboard`,
unlike `pencil`/`pointer`): a receiver MUST NOT send `audioRequest`, and a
sender MUST NOT emit audio media frames, when the peer's `pv` is below 12.
Audio is opt-in per receiver via `audioRequest`/`audioState` (section 6);
it is never sent unrequested.

### 5A.1 Framing: the typed marker byte

Section 4's channel demux is a documented heuristic, not a foundation to
extend: it works only because Annex B start codes guarantee a NUL byte and
control messages are JSON. Audio frames instead start with a **reserved
one-byte marker**, `0x01`, that both the JSON-control shape (starts with
`{`, 0x7B) and the legacy video shape (also starts with `{`, the telemetry
prefix) can never produce:

```
[0x01][subtype: 1 byte][subtype-specific body]
```

A receiver checks this byte **before** running the section 4 demux at all.
Because audio frames are gated on `pv` 12, a peer below that version never
receives one, so introducing this discriminator needs no two-phase
migration — it only ever appears on a wire both ends have already agreed
can carry it. Senders MUST NOT emit an audio media frame to a peer whose
`pv` is below 12.

Two subtypes exist:

**`0x01` — config.** Sent once when audio starts (and again if the format
changes) so the receiver can build a decoder before any packet arrives:

```
[sampleRate: uint32 BE][channelCount: uint8][cookieLength: uint16 BE][cookie: cookieLength bytes]
```

`cookie` is the AAC AudioSpecificConfig (the MPEG-4 "magic cookie") a
receiver needs to construct a `CMAudioFormatDescription` (or equivalent).
The iOS and Mac receivers treat a config (or `0x03` PCM config) whose
`sampleRate` is outside 7350–768000 Hz, or whose `channelCount` is outside
1–7, as malformed and drop it, keeping the current audio format; video is
unaffected. Every AAC frequency-table rate is inside that range, and the Mac
only builds an AAC config for 1–7 channels (it captures 2), so this changes
nothing on the wire. (The Android receiver additionally plays only 1–2
channels and 8000–96000 Hz.)

**`0x02` — packet.** One encoded AAC-LC access unit:

```
[sequence: uint32 BE][capturedAtMs: int64 BE][durationMs: uint32 BE][payloadLength: uint32 BE][payload: payloadLength bytes]
```

* `sequence` starts at 1 and increments by one per packet sent this
  capture generation; informational (packet loss/reorder detection), not
  required for playback since TCP does not lose or reorder bytes.
* `capturedAtMs` is milliseconds since the Unix epoch **on the sender's
  clock**, taken from the audio sample's own capture presentation
  timestamp — the same coordinate space as the video telemetry prefix's
  `cap` field (section 5.1), so a receiver reuses the same ping/pong clock
  offset (section 8.1) to schedule audio relative to when the video for the
  same instant is appearing. Senders MUST NOT derive this from send/arrival
  time.
* `payload` is a raw AAC-LC access unit with **no ADTS header** — the
  format description already carries what an ADTS header would repeat.

A malformed or truncated audio frame (wrong marker, unknown subtype, or a
declared length that does not fit the available bytes) MUST be ignored,
never treated as fatal — the same tolerance section 6 requires for control
messages.

### 5A.2 Codec

AAC-LC, 48 kHz, stereo, ~128 kbps. Senders MUST NOT substitute another
codec; a receiver that cannot decode AAC-LC has no fallback and simply
does not offer Audio.

### 5A.3 No literal negative latency

Audio cannot play before it has arrived. A receiver-local "play audio
earlier" offset is therefore implemented by holding *video* back instead
(non-normative — purely receiver-local presentation timing, described for
implementers in Appendix B). Nothing about this crosses the wire: the sync
offset is never sent to the sender.

## 6. Control messages

Control messages are JSON objects encoded as UTF-8, each in its own frame
(section 3), each with a **`type`** field holding a string discriminator.
All other fields are type-specific.

Two rules make the protocol evolvable, and both are **normative**:

* **Unknown `type` values MUST be ignored** (logging is fine, but at most
  once per type, not per message: input types arrive at hundreds of
  messages per second). A newer peer may send types this implementation
  predates; that is normal, not an error.
* **Unknown fields on a known type MUST be ignored**, and optional fields
  MUST be tolerated when absent. New fields are added without a version
  bump.

An unparseable control payload (not JSON, or no `type`) MUST be ignored,
not treated as fatal.

Numbers are JSON numbers; nothing distinguishes int from float on the wire.
Coordinates use the conventions of section 7.

### 6.1 Receiver to sender

| `type` | Since | Fields | Purpose |
|---|---|---|---|
| `hello` | pv 1 | `pixelsWide`, `pixelsHigh`, `scale`, `device`?, `id`?, `pv`?, receiver UI fields?, `effHz`?, `adaptiveTelemetry`?, `cost`?, `saveData`?, `saveDataAnswer`?, `vr`? | Identify the panel; `vr` says it sends video receipts (section 8.3); (re)sent on connect, rotation, receiver UI preference change, or a change of the adaptive keys (section 6.20) |
| `ping` | pv 1 | `t` | Liveness + clock sync probe |
| `touch` | pv 1 | `phase`, `x`, `y`, `t`? | Finger input |
| `scroll` | pv 1 | `dx`, `dy` | Two-finger scroll |
| `gesture` | pv 1 | `name` | Semantic receiver gesture |
| `pencil` | pv 3 | `phase`, `x`, `y`, `pressure`, `azimuth`, `altitude`, `rotation`, `t`? | Stylus input |
| `proximity` | pv 3 | `entering`, `x`, `y` | Stylus hover enter/leave |
| `keyboard` | pv 4 | `action`, plus fields per `action` (below) | Keyboard input |
| `pointer` | pv 5 | `action`, plus fields per `action` (below) | Pointer/click gestures |
| `displayModeRequest` | pv 7 | `mode` (`mirror` or `extend`) | Request a Mac-authoritative mode transition |
| `allowInputRequest` | pv 8 | `allowed` (bool) | Request the Mac-authoritative input gate state |
| `videoRequest` | pv 9 | `enabled` (bool) | Request Mac video capture/encode/transmission on or off |
| `nativeAppGesture` | pv 10 | `kind` (`magnify` or `rotate`), `phase` (`began`, `changed`, `ended`, or `cancelled`), `delta` (number) | Continuous foreground-app gesture lifecycle |
| `audioRequest` | pv 12 | `enabled` (bool) | Request Mac system-audio capture on/off for this receiver |
| `mirrorDisplayRequest` | pv 13 | `selectedUUID`? | Select Auto (absent/null) or a specific stable display UUID as the Mirror capture source |
| `extendShapeRequest` | pv 14 | `shape`, `useFullDisplay` (bool), optional `desktopSize` | Request an Extend virtual-display shape change (section 6.7) |
| `maxFPSRequest` | pv 15 | `enabled` (bool), `maxFPS` (int) | Request this peer's receiver-enforced max-FPS enforcement (section 6.8) |
| `smartTouchProbe` | pv 20 | `id` (int), `x`, `y` | Smart Touch (Experimental): ask whether the element at a normalized point is scrollable |
| `sessionInviteResponse` | pv 21 | `id`, `result` | Answer a `sessionInvite` (section 6.9) |
| `keyboardState` | additive (welcome feature `textCaret`) | `open` (bool) | The on-screen keyboard opened or closed, so the sender can follow the text caret (section 6.11) |
| `kf` | pv 1 | none | Request an IDR (section 5.3) |
| `stats` | pv 1 | free-form, `diag`?, adaptive telemetry keys? | Receiver-side telemetry for the sender's log and, while announced, the adaptive controller (section 6.20) |
| `sleeping` | pv 2 | none | Device locked; session ends, reconnect on wake expected |
| `closing` | pv 2 | none | App quit; session ends for good |

**`hello`** MUST be the first message a receiver sends on every new
connection, because the sender sizes its virtual display from it and can do
nothing before it arrives.

`nativeAppGesture.delta` is incremental: magnification is the fractional
change since the preceding sample and rotation is radians since the preceding
sample. Magnify and rotate lifecycles MAY overlap. A sender MUST ignore a
`changed`/terminal phase without an active matching `began`.

* `pixelsWide`, `pixelsHigh` (int): the panel size in **physical pixels**,
  in the panel's **current orientation** (portrait swaps them). Each MUST
  be in 0...32768 (0: not measured yet; the sender then uses its fallback
  size).
* `scale` (number): the device's UI scale factor (2 or 3 on Apple
  hardware). The sender uses it to pick a sensible point-size for the
  virtual display. It MUST be in 0.25...16.
* A sender refuses a `hello` whose `pixelsWide`, `pixelsHigh` or `scale` is
  outside those ranges and ends the session (no device has such a panel),
  and ignores a `hello` that doesn't parse (a field of the wrong JSON type,
  or a fractional or out-of-range integer) as if it was never sent. The
  other numeric fields are optional hints the sender bounds where it uses
  them.
* `device` (string, optional): device kind for UI text: `"iPhone"` or
  `"iPad"` from the iOS receiver, `"Mac"` from the Mac receiver,
  `"Android"` from the Android receiver. Free-form; a sender MUST NOT gate
  security on it. The official sender uses it only for naming, for
  `updateRequired.target`, and to recognize a Mac receiver (section 6.4).
* `id` (string, optional): stable per-install UUID. MUST match the Bonjour
  TXT `id`. Senders use it to recognize the same physical device across
  transports and renames.
* `pv` (int, optional): the receiver's protocol version. **Absent means
  1** (every pre-handshake install).
* `cursorPort` (int, optional, **removed**): formerly advertised the UDP
  cursor side channel. Current receivers never send it; current senders
  ignore it. Cursor positions always travel over the main transport.
* `requestedMode` (string, optional, pv 21): `mirror` or `extend`, the mode
  the receiver asked for with its own pending Connect (section 6.9).
* `addrs` (array of strings, optional): every IP address the receiver is
  reachable on (section 6.4). Link-local IPv6 entries carry no zone id.
  The receiver SHOULD re-send `hello` when this set changes (a cable
  plugged mid-session creates the interface the sender must probe).
  Additive at `pv` 3, no bump.
* `maxEncodeWide` / `maxEncodeHigh` (int, optional): the receiver's decode
  ceiling in pixels (section 6.5) — the largest stream it can sustain,
  independent of the panel size it announced. Additive at `pv` 3, no bump.
* `maxFPS` (int, optional): the receiver's real maximum display refresh
  rate in Hz (section 6.6) — e.g. 60, or up to 120 on a ProMotion panel.
  Additive, no bump. Absent means the sender assumes a safe 60.
* `trayEnabled` / `keyboardButtonEnabled` (bool, optional, pv 6): the
  receiver's persisted local UI preferences. They let the sender present
  per-receiver controls initialized to the receiver's actual state.

A receiver MUST re-send `hello` on the live connection whenever its
announced dimensions change (rotation). The sender rebuilds the display in
response; the official sender debounces this by 300 ms so an orientation
flurry settles into one rebuild, and replies to *every* `hello` with a
fresh `welcome` (receivers treat repeats idempotently).

**`ping`** carries `t` (number): milliseconds since the Unix epoch on the
receiver's clock. The sender MUST reply with `pong` echoing `t` (section
6.2, 8.1). Receivers SHOULD ping every ~2 s; see section 8.2 for why this
cadence is load-bearing.

**`touch`** carries `phase` (string): one of `"began"`, `"moved"`,
`"ended"`, `"cancelled"`; `x`, `y` (numbers): normalized position (section
7); `t` (number, optional): the event timestamp expressed **in the
sender's clock** (the receiver adds its measured clock offset before
stamping, so the sender can compute input latency without its own sync).
Senders MUST tolerate an absent `t` (it is omitted until the offset is
known).

**`scroll`** carries `dx`, `dy` (numbers): scroll deltas in **video
pixels** (section 7) with **natural-scrolling sign** (content follows the
fingers: fingers moving down produce positive `dy` and the scrolled content
moves down).

**`gesture`** carries `name` (string), identifying a semantic gesture rather
than a sequence of touch events. The sender MUST ignore unknown names. The
official receiver recognizes these gestures:

* `"missionControl"`: three-finger swipe up.
* `"appExpose"`: three-finger swipe down.
* `"nextSpace"`: three-finger swipe left.
* `"previousSpace"`: three-finger swipe right.
* `"showDesktop"`: four- or five-finger spread.
* `"launchpad"`: four- or five-finger pinch.
* `"spotlight"`: three-finger tap.
* `"controlCenter"`: a one-tap receiver control (no gesture).
* `"menuBar"`: a one-tap receiver control that reveals and focuses the menu
  bar (no gesture). Momentary; no visibility state is reported.

The receiver may also send any of these from a one-tap control.

Three-finger gestures require a directional movement rather than a tap; the
four- and five-finger gestures require a meaningful change in fingertip
spread. These semantic messages do not replace touch or scroll messages for
ordinary input.
This additive message does not require a protocol-version bump.

**`pencil`** (pv 3) carries `phase` (string): `"down"`, `"move"`, `"up"`,
or `"hover"`; `x`, `y`: normalized position; `pressure` (number): 0 to 1;
`azimuth`, `altitude` (numbers): stylus orientation in radians (altitude
pi/2 = perpendicular to the screen); `rotation` (number): barrel roll in
radians, currently always 0; `t`: as in `touch`. A `"move"` while the pen
is up is a hover move.

**`proximity`** (pv 3) carries `entering` (bool) and the normalized `x`,
`y` where the stylus entered or left hover range.

**`smartTouchProbe`** (pv 20) asks the sender to classify the Accessibility
element under normalized `x`, `y`. The sender MUST answer every probe it
receives with `smartTouchProbeResult` echoing `id`; any failure (no
Accessibility permission, no element, input not allowed) answers
`scrollable: false`. The reply may also carry `windowDrag: true` when the
point is on a standard window's title bar or empty toolbar space; a
receiver MUST treat a missing `windowDrag` as `false`. A receiver MUST NOT
send it to a sender below pv 20, and MUST treat a missing or late reply as
`false`.

**Pencil fallback (normative):** a receiver MUST NOT send `pencil` or
`proximity` to a sender whose `pv` is below 3; it MUST degrade the stylus
to `touch` events instead. (An old sender would ignore the unknown types
and the stylus would go dead; the fallback keeps it usable.)

**`keyboard`** (pv 4; extended at pv 6) carries `action` (string): `"text"`,
`"press"`, `"down"`, `"up"`, `"modifierDown"`, `"modifierUp"`, or `"cancel"`, plus fields specific to it:

* `"text"` — committed Unicode text: `text` (string), the finished
  characters to type (a whole composed/IME commit, an emoji, or an ordinary
  run of typed characters — never intermediate/marked composition state).
  `{"type":"keyboard","action":"text","text":"…"}`
* `"press"` — one atomic key with no down/up lifecycle to track: `usage`
  (int), a USB HID keyboard-page (0x07) usage number (below), and optional
  named `modifiers` (pv 6) for shortcut execution.
  `{"type":"keyboard","action":"press","usage":42}`
* `"down"` / `"up"` — a hardware key's lifecycle, for keys a sender must
  hold (arrows, modified shortcuts): `usage` (int, as above), `modifiers`
  (array of strings, optional, absent means none). Every `"down"` a
  receiver sends MUST be followed by a matching `"up"` (or by disconnect —
  senders MUST release a still-held key on session loss regardless).
  `{"type":"keyboard","action":"down","usage":80,"modifiers":["shift"]}`
  A `"down"` MAY carry `repeat` (bool, additive, no `pv` bump): `true`
  marks the receiver's own key repeat for a key it already sent down and
  has not released. A sender SHOULD post it as an auto-repeat key-down
  only while that key is held and MUST ignore it otherwise; a sender that
  doesn't know the field treats it as the duplicate down it already
  ignores.
* `exactModifiers` (bool, additive, no `pv` bump) MAY be carried by
  `"press"`, `"down"` and `"up"`. By default a sender posts a key with its
  own `modifiers` **plus** every modifier the receiver holds down with
  `"modifierDown"` (the Mac Receiver forwards Shift as a held modifier and
  relies on that). `true` asks for exactly the message's own `modifiers`,
  none of the held ones. A sender that understands it lists
  `"exactKeyModifiers"` in `welcome.features`; a receiver sends the field
  only to such a sender, and treats every other sender as adding the held
  modifiers. Such a sender SHOULD keep the flags a key went down with for
  that key's repeats, its `"up"` and any release on cancellation, whatever
  those messages say. It changes only how a key's flags are composed:
  every input gate (consent, Allow Input, View Only, revocation) applies
  exactly as before. Anything but `true` means the default. The official
  iOS receiver uses it for the arrow keypad's own Shift, Option and
  Command, so they never mix with the tray's latched modifiers.
  `{"type":"keyboard","action":"down","usage":79,"modifiers":["shift"],"exactModifiers":true}`
* `"modifierDown"` / `"modifierUp"` (pv 6) — a synthetic modifier's held
  lifecycle: `modifier` is one of `"command"`, `"option"`, `"control"`, or
  `"shift"`. Every down MUST be followed by an up; senders MUST also release
  all held modifiers on pause, input disable, migration, or session loss.
* `"cancel"` (pv 6) — release every synthetic input state held for this
  session. Receivers send it before hiding or materially changing the active
  control profile; it is idempotent.

Named protocol modifiers (not raw platform modifier bit masks): `"shift"`,
`"control"`, `"option"`, `"command"`, `"capsLock"`. Senders MUST ignore
unrecognized modifier names.

`usage` values are USB HID Usage Tables keyboard-page (0x07) usage numbers.
Senders MUST validate `usage` (an integral value in `0...65535`) and MUST
ignore an out-of-range, non-integral, or unrecognized value rather than
treat it as fatal. The official Mac Receiver sends any key of a physical
keyboard: letters, digits and punctuation (4–56), F1–F12 (58–69) and
F13–F20 (104–111), Insert/Help (73), Home (74), Page Up (75), End (77),
Page Down (78), the keypad (83–99, 103, 133), the ISO key (100) and the JIS
keys (135, 137, 144, 145). The usage names a physical key, so the
sender's own keyboard layout decides the character. The special keys the
iPhone and iPad apps send:

| Usage | Key |
|---|---|
| 40 | Return / Enter |
| 41 | Escape |
| 42 | Delete / Backspace |
| 43 | Tab |
| 44 | Spacebar |
| 76 | Delete Forward |
| 79 | Right Arrow |
| 80 | Left Arrow |
| 81 | Down Arrow |
| 82 | Up Arrow |

**Keyboard fallback (normative):** a receiver MUST NOT send `keyboard`
messages to a sender whose `pv` is below 4, and SHOULD NOT offer keyboard
input UI at all while connected to one (there is no legacy fallback path —
unlike pencil, a receiver simply has nothing useful to degrade to).

**`pointer`** (pv 5) carries `action` (string): `"move"`, `"moveRelative"`,
`"down"`, or `"up"`, plus fields specific to it. Decouples cursor movement
from button state — unlike `touch`, moving the pointer never implies a
mouse button, and a button press/release is a separate, explicit message
carrying its own click count and button identity:

* `"move"` — absolute cursor move: `x`, `y` (numbers), normalized position
  (section 7). No button implied.
  `{"type":"pointer","action":"move","x":0.42,"y":0.7}`
* `"moveRelative"` — relative cursor move from the Mac's own current
  cursor position (never a touch location): `dx`, `dy` (numbers), in
  **video pixels** (section 7), same convention as `scroll`'s deltas. No
  button implied.
  `{"type":"pointer","action":"moveRelative","dx":4,"dy":-2}`
* `"down"` — a mouse button going down at the Mac's *current* cursor
  position: `button` (string, `"left"` or `"right"`), `clickCount` (int,
  1/2/3 for single/double/triple click — mirrors
  `NSEvent.clickCount`/`CGEventClickState`). Every `"down"` a receiver
  sends MUST be followed by a matching `"up"` (or disconnect — senders
  MUST release a still-held button on session loss regardless, same
  contract as `keyboard`'s `"down"`/`"up"`).
  `{"type":"pointer","action":"down","button":"left","clickCount":1}`
* `"up"` — the matching release: `button`, `clickCount` (as above).
  `{"type":"pointer","action":"up","button":"left","clickCount":1}`

Senders MUST validate `button` and MUST ignore an unrecognized value
rather than treat it as fatal (a future button name is a no-op, not a
disconnect).

**Pointer fallback (normative):** a receiver MUST NOT send `pointer`
messages to a sender whose `pv` is below 5; it MUST degrade to the legacy
`touch` click-drag behavior instead (finger down/moved/up mapped straight
to left mouse down/dragged/up, as before pv 5) — there is a full working
fallback, unlike keyboard, so pointer/click gestures degrade gracefully
rather than disappearing.

**`stats`** is free-form telemetry the sender only logs, so both ends stay
diagnosable from one log file. The official receiver sends it every ~5 s
with fields like `transport`, `fps`, `mbps`, `e2e50`, `e2e95`, `enc50`,
`rtt`, `stalls`, `dec50`, `ph50`, `ph95`, `offsetKnown`. No field is
normative; senders MUST accept any object. While streaming diagnostics are
on, the official receiver adds `diag` (section 6.2.1). While the Mac announces
adaptive mode, it sends `stats` every ~2 s with the telemetry keys of section 6.20.

**`sleeping`** and **`closing`** let the
sender distinguish "device locked, it will come back" (keep listening for a
wake, tear the display down in the meantime) from "user quit the app" (end
the session, stop redialing). Both are courtesy messages sent best-effort
right before the receiver closes the connection; senders MUST NOT rely on
receiving them (a cut cable produces neither).

Over QUIC (2.4), closing the connection discards stream data the sender
has not read yet, and the end of Video or Audio is not ordered with data
on Control. A receiver that sends `closing` for a deliberate Disconnect
therefore SHOULD leave the connection and all its streams open until the
sender closes it, for a bounded time (the iPhone, iPad and Mac receivers
wait up to 3 s; the Android receiver has no QUIC listener). A sender ends
the session on `closing`, which closes the connection. Nothing on the wire
changes; a receiver that closes at once only risks the sender reading
the goodbye as a dropped link.

### 6.2 Sender to receiver

These ride the same connection as video and MUST satisfy the demux rule of
section 4.

| `type` | Since | Fields | Purpose |
|---|---|---|---|
| `pong` | pv 1 | `t`, `mt` | Clock-sync reply |
| `ping` | pv 1 | `drops`?, `encDrops`?, `netDrops`?, `pending`?, `inp50`?, `inp95`?, `capFps`?, `vr`?, `diag`?, `adaptive`? | Liveness + sender health; `adaptive` announces section 6.20; `vr` asks for video receipts (section 8.3) |
| `cursor` | pv 1 | `x`?, `y`?, `v` | Cursor position/visibility |
| `cursorImg` | pv 1 | `nw`, `nh`, `ax`, `ay`, `png` | Cursor sprite |
| `welcome` | pv 2 | `pv`, `min` | Sender's side of the version handshake |
| `updateRequired` | pv 2 | `target`, `store`, `message` | Peer must update to continue |
| `displayState` | additive | `state` (`running` or `paused`) | Capture pause state for receiver UI/input gating |
| `receiverUI` | pv 6 | `trayEnabled`?, `keyboardButtonEnabled`? | Update persisted receiver-local UI preferences |
| `inputReset` | pv 6 | none | Clear the receiver's local latched/temporary modifier state |
| `displayModeState` | pv 7 | `mode` (`mirror` or `extend`) | Mac-authoritative confirmed capture mode |
| `allowInputState` | pv 8 | `allowed` (bool) | Mac-authoritative input gate state |
| `videoState` | pv 9 | `enabled` (bool), `width`, `height` | Mac-authoritative video state and retained mapping geometry |
| `audioState` | pv 12 | `enabled` (bool) | Mac-authoritative confirmed system-audio production state |
| `mirrorDisplayState` | pv 13 | `selectedUUID`?, `displays` (array) | Mac-authoritative confirmed Mirror capture-source selection + display inventory |
| `extendShapeState` | pv 14 | `shape`, `useFullDisplay` (bool), `desktopSize` (always sent by a Mac that supports it) | Mac-authoritative confirmed active Extend shape (section 6.7) |
| `smartTouchProbeResult` | pv 20 | `id` (int), `scrollable` (bool), `windowDrag` (bool, optional) | Reply to `smartTouchProbe` |
| `maxFPSState` | pv 15 | `enabled` (bool), `maxFPS`, `availableTiers` (array), `encoderSafeFPS`, `requestedFPS`, `effectiveFPS`, `reason` | Mac-authoritative confirmed max-FPS enforcement + diagnostic ceilings (section 6.8) |
| `mirrorUnavailable` | pv 17 | `reason` (currently always `noUsablePhysicalDisplay`) | Mirror has no usable physical display (headless Mac) — offer the receiver a chance to switch to Extend |
| `sessionInvite` | pv 21 | `id`, `initiator`, `intent`, `mode`, `awaitingSender` (bool) | Ask the receiver to admit this display session (section 6.9) |
| `sessionInviteCancel` | pv 21 | `id` | The sender withdrew or declined this invitation |
| `textCaret` | additive (welcome feature `textCaret`) | `v` (1/0), `x`, `y`, `w`, `h`, `s` | The focused text caret's rectangle, normalized to the streamed display or Window canvas (section 6.11) |

**`pong`** echoes the `t` from the receiver's `ping` unchanged and adds
`mt`: milliseconds since the Unix epoch on the sender's clock at the moment
of the reply. See section 8.1.

A `pong` without `t` or `mt` carries nothing: receivers MUST ignore it, as
every shipped receiver does (iOS and Mac 2.0 to 2.2.1, Android 2.0). The
official Mac sender sends a bare `{"type":"pong"}` on a Built-In Tailscale
connection while its screen is still, when Keep Remote Connections Ready is
on (Settings > Streaming > Experimental, off by default), to keep that TCP
connection's send window open. It is not a new message and needs no
protocol version.

**`ping`** (sender-to-receiver) is primarily a liveness beat (section
8.2). The official sender piggybacks send-side health counters on it for
the receiver's performance overlay: `encDrops`/`netDrops` (frames dropped
at the encoder / network stage), `drops` (legacy combined counter, superseded
by `encDrops`), `pending` (in-flight sends), `inp50`/`inp95` (input latency
percentiles, ms), `capFps` (capture rate), `vr` (asks for video receipts,
section 8.3), and `diag` while streaming diagnostics are on (section 6.2.1). All fields optional, informational
only. Note the asymmetry: the receiver's `ping` solicits a `pong`; the
sender's does not.

#### 6.2.1 Streaming diagnostics summary (`diag`)

Optional and additive: no `pv` bump, no welcome feature. An end with
streaming diagnostics switched on (docs/performance/diagnostics.md) adds a
`diag` object to messages it already sends: the sender to its `ping`
(every ~2 s), the receiver to its `stats` (every ~5 s, ~2 s under adaptive streaming). A peer that does not
know it ignores it; absence means "no diagnostics" and changes nothing. It
never affects trust, input, capture, encoding or presentation; it only feeds
the other end's diagnostics view and its bottleneck classifier.

`diag` is `{"v":1, ...}` with numbers only (rounded to 0.1), all optional,
describing the sending end's last completed 5 s window (until the first
window completes, the window so far: then `wseq` is absent). Unknown `v` or
keys are ignored; values are clamped to 0…1,000,000 and anything that is not
a number is dropped.

- Both ends: `wseq` (the window's number, 1, 2, … per recorder, never
  reused below the 1,000,000 value ceiling: a recorder that runs past it,
  about 58 days of 5 s windows, sends 1,000,000 for every later window, as it
  does in `wps`; absent while the window is partial). The receiver sends its
  `stats` every ~5 s, or every ~2 s while the Mac announces adaptive mode
  (6.20). At ~2 s the same window is usually reported two or three times
  (count it once); at ~5 s about once, and because the two cadences drift
  a window is sometimes never reported.
- In the sender's `ping`: `tgt` (target FPS), `capU` (complete capture
  frames/s; absent without display capture, e.g. Window view), `idle` (share
  of capture callbacks reporting idle), `hz` (source refresh, when known),
  `sub` (encoder submissions/s), `enc95` (encode ms), `snd95` (send
  completion ms), `busy` (encoder-busy share of admitted frames), `bp`
  (send-backpressure share), `cmp95` (Window view compose ms), `cmpFps`
  (composites/s).
- In the receiver's `stats`: `wid` (a random number per receiver session:
  with `wseq` it names one window), `wps` (the sender `wseq` the receiver had
  last received when this window began; absent if none had arrived: a
  sender `wseq` the sender completed at or after some moment proves, by
  causality alone, that the receiver window began after that moment),
  `arrFps`, `arr50`/`arr95` (frame arrival interval ms), `gap250` (arrival
  gaps over 250 ms), `enqFps` (frames enqueued for presentation/s), `qAge95`
  (presenter queue age ms), `dec95`/`decN` (decode ms and samples, Metal path
  only), `rtt` (control round trip p50, ms) and `jit` (its jitter, ms: a
  session value, not a window value, sent only after 8 RTT samples); and,
  only while the receiver reads or searches for the Performance Lab
  fixture's frame-ID strip (docs/performance/performance-lab.md): `fidU`
  (source-unique fixture frames/s), `fidDup`, `fidSkip` (duplicate and
  provably missing IDs; these three only in a window where a strip was read),
  `fidBad` (unreadable strips), `fidUnx` (frames not examined while the
  reader searched for a lost strip) and `fid95` (interval between unique
  fixture frames, p95 ms).

Removed (nothing read them): `dup`, `enc50`, `age95` (sender) and `qMax`,
`fidN` (receiver). A peer that still sends them is ignored as before; an
older peer that sends no `wseq`/`wid`/`wps` is still understood (its
summaries just cannot be counted once per window or tied to a moment).

The frame header fields `cap`/`snd` are unchanged.

**`cursor`**: `v` is 1 (visible) or 0 (hidden). When visible, `x`, `y`
give the normalized position (section 7); when hidden they MAY be absent.
In Mirror and Extend the official sender's hidden reports carry `x`, `y`
while the Mac cursor is on another display: normalized to the receiver's
display, so outside 0..1, with `"why":"display"`. They are at most 30 per
second and only when the position changed. A receiver MAY use them to point
at the cursor (an off-screen locator) and MUST NOT draw the cursor itself
from a hidden report; receivers that ignore them behave as before. They
also carry `rx`, `ry` (optional, four decimals, 0..1): where the
receiver's own pointer input takes over on its display while the Mac
cursor is elsewhere, normalized like `x`, `y`. A receiver MAY mark that
point; it is never a cursor position, and `"why":"pane"` reports do not
carry it. A visible report's `x`, `y` are always inside 0..1. In Window mode, while the
Mac cursor is over no pane and the receiver is not driving the workspace
pointer, hidden reports carry `x`, `y` in canvas coordinates extended from
the active pane's mapping, with `"why":"pane"` and that pane's visible
rectangle `px`, `py`, `pw`, `ph` (normalized to the canvas), at the same
rate limit; a plain hidden report follows when this stops applying.
The cursor rides the control path rather than being baked into the video
so it moves at input rate, not at video latency; the official sender reads
the Mac cursor every 8 ms and sends a position whenever its four-decimal
value changes, so up to about 120 updates/s while it moves and none at rest.
Receivers without cursor rendering MAY ignore both cursor messages. A
receiver MAY draw the cursor on its own display refresh, a short delay
behind the newest report, interpolating between two consecutive reported
positions; it MUST NOT draw a position past the newest report.

**`displayState`** carries `paused` when the user pauses capture and
`running` after every successful capture start, including initial capture,
resume, mode replacement, and recovery. Receivers SHOULD keep the last video
frame visible and indicate that the display is paused; they SHOULD ignore
interactive input while paused. This is additive and unknown message types
remain safe to ignore.

**`receiverUI`** updates only the supplied receiver-local preference fields;
missing and unknown fields are ignored. **`inputReset`** accompanies a sender
input-disable transition so the receiver cannot retain a visually latched
modifier after the sender has safely released its synthetic input state.

**`displayModeRequest`** (receiver → Mac, pv 7) carries `mode` (`mirror` or
`extend`). The Mac owns the transition and MUST use its normal capture/display
mode path rather than treating the request as confirmation. Once setup has
succeeded, it sends **`displayModeState`** with the actual active mode. It also
sends that state after Mac-originated changes and on a newly established
session, so the receiver never infers mode from dimensions or display shape.

A failed transition produces no reply at all — the sender MUST NOT confirm a
mode it did not enter. A mode switch normally rebuilds the sender's session,
so the confirming `displayModeState` legitimately arrives on the *next*
connection; receivers SHOULD therefore keep a request outstanding across that
reconnect, and SHOULD retire it on a local deadline rather than wait forever.

**`mirrorUnavailable`** (Mac → receiver, pv 17): sent instead of immediately
failing the session when `mode` is `mirror` and the Mac has no usable
physical display (e.g. lid closed, no external monitor, or displays still
asleep after a wake). Before sending it the Mac asks macOS once to wake its
displays (the public user-activity call Wake & Connect also uses) and waits
up to 8s for a physical display to become stably usable; if one does, Mirror
starts and no offer is sent. This is purely
additive UX around a known limitation — it does not add a new mode-switch
mechanism. A receiver that understands it MAY present an offer to switch to
Extend; accepting sends the EXISTING `displayModeRequest` (`mode: extend`)
described above, which the Mac handles exactly like any other mode request.
The Mac holds the authenticated connection open for a bounded window
(currently 30s) waiting for that request before failing Mirror with its
normal error; a receiver that declines, disconnects, or simply never
responds gets the exact same outcome a receiver that never saw the offer at
all would. If a physical display becomes stably usable during that window,
the Mac starts Mirror by itself and sends `displayModeState`, so a receiver
MAY let the user wait instead of choosing (the offer is then moot).
Receivers below pv 17 are never sent this message and see today's immediate
Mirror failure (after the same bounded wait for a display).

**`videoRequest` / `videoState`** (pv 9) control video production without
changing the logical session. When disabled, the sender stops capture,
encoding, and video-frame transmission but keeps the connection and all input
messages active. `videoState.width` / `height` carry the last or intended
encoded dimensions so absolute input remains mapped to the same display even
when no decoder format exists. A receiver MUST discard the previously
presented frame when it receives `enabled: false`. Re-enabling starts a fresh
encoder stream with SPS/PPS and an IDR. Receivers MUST NOT send `videoRequest`
below pv 9; senders keep video enabled for older receivers.

When the Mac advertises `preserveCaptureMode`, a mobile receiver may include
`preserveCaptureMode: true` with `enabled: false`. The Mac keeps active
capture assignments and any live Extend display identities while pausing
video. A subsequent Video On resumes those assignments in the same sessions.
A receiver can include `resumeWindow: true` with `enabled: true` when it knows
the Mac supports Window mode. The Mac selects Window for that receiver before
rebuilding its capture. Other receivers retain their assignments.

**`audioRequest` / `audioState`** (pv 12) control Mac system-audio capture
independently of video, per receiver — each receiver's own request, not a
Mac-wide toggle like `videoRequest`. The Mac confirms the actual state with
`audioState`; a receiver MUST treat `audioState` as authoritative rather
than assuming its request was honored. Disabling stops capture, encoding,
and audio-frame transmission — the Mac SHOULD stop ScreenCaptureKit's own
audio capture, not merely withhold already-captured samples. Video Off does
NOT imply Audio Off and Audio On does NOT imply Video On; they are
independent. Receivers MUST NOT send `audioRequest` below pv 12, and a
sender below pv 12 never emits audio media frames (section 5A) regardless.

**`cursorImg`** delivers the current cursor sprite: `png` is the base64 of
a PNG (kept under 24000 bytes pre-encoding, see section 4); `nw`, `nh` are
the sprite's width/height **normalized to the display size**, so the
receiver can scale it without knowing the sender's HiDPI factor; `ax`, `ay`
are the hotspot **normalized within the sprite** (0..1 of its own size).
Newer Macs add `pw`, `ph`: the sprite's size in Mac points (Window mode
sizes it with the pane's scale, section 6.10). Sent when the sprite changes
and re-sent after reconnects.

### 6.3 Cursor side channel (UDP) — removed

Historical: an optional unauthenticated UDP channel carried `cursor`
positions (`hello.cursorPort`, `cursorAck`). It is removed: receivers do not
listen on UDP and senders never open it, so cursor positions and sprites
travel over the authenticated main transport. The per-session sequence `s`
rule still applies: the receiver MUST drop any `cursor` message whose `s` is
not greater than the highest seen, and a message without `s` applies
unconditionally.

### 6.4 Cable upgrade (`hello.addrs`)

A Mac-to-Mac cable — Thunderbolt/USB4 (Thunderbolt Bridge) or plain USB-C
on recent macOS (host-to-host networking, gated by the "allow accessory"
consent on each Mac) — appears as a network interface on both ends. It is
always the better path than WiFi, but nothing guarantees a Bonjour dial
lands on it: mDNS resolution under an interface-restricted dial can stall,
and an unrestricted dial races all resolved addresses and often keeps
WiFi.

`hello.addrs` closes the gap. A receiver that can carry a session over a
host-to-host cable (today: a Mac — a cabled phone reaches the sender over
usbmuxd instead, and a phone's advertised WiFi address would only invite
a false "upgrade" onto a path that still crosses its radio) lists the
addresses it is reachable on; a sender whose live TCP session runs over WiFi SHOULD
periodically probe those addresses (link-local IPv6 re-scoped to each of
its own plausible interfaces) with WiFi forbidden, and on the first probe
that connects over a non-WiFi path, move the session onto it: the probe
connection simply becomes the session connection, and the receiver's
newcomer handling (a newcomer proves itself with bytes before it may
replace a live session) swaps it in cleanly. The abandoned WiFi socket is closed
by the sender. A sender already on a wired path, or on the USB (usbmuxd)
binding, does not probe.

The upgrade is one-way by design. When the sender judges that a session
rides the direct host-to-host cable — a wired path, to a link-local peer
address (fe80::/10 or 169.254/16), on a receiver class that can be cabled
(today: a Mac; all three conditions, since link-local peers also occur on
bridged or DHCP-less LANs where no cable joins the two machines) — it
SHOULD treat the death of that connection as intent and end the session
rather than redial over WiFi: pulling the cable is how a person
deliberately ends a session, and a WiFi fallback would resurrect what
they just closed. Every other session death keeps the reconnect loop: a
radio drop is never intent, and a routed wired path (a docked sender
streaming to a receiver on WiFi) going quiet says nothing about a cable.
Once a sender decides to redial, the dial's own failures follow the
normal reconnect rules — only the death of the live cable connection
itself is intent.

**`welcome`**: the sender's `pv` and `min` (the oldest receiver `pv` it
still supports). Sent in response to every `hello`. A receiver whose own
`pv` policy is not met by the sender (`welcome.pv < ` its minimum) is the
only party that can detect an outdated sender and SHOULD tell its user to
update the sender. A receiver that never gets a `welcome` at all is talking
to a pre-pv-2 sender and MUST assume sender `pv` 1. An optional boolean
`privacyShield` says whether the Mac covers its own screens while this
receiver is connected (on by default for remote connections, off for local
ones); receivers show it briefly after each connection and ignore it when
absent. An optional string `user` (at most 64 characters) is the
full name of the person signed in on the Mac, so receivers can tell
same-named Macs apart; the Mac's owner can turn it off. It is only ever
sent here, inside the authenticated session, never in discovery. Receivers
keep it for that paired Mac and drop it when a `welcome` arrives without it.

**`updateRequired`**: the sender declares the pairing unsupported until the
receiver updates. `target` names the end that must act (`"ios"` for the
iPhone/iPad app, `"mac"` for the Mac receiver, `"android"` for the Android
receiver, chosen from `hello.device`), `store` is a
platform-appropriate update URL, `message` is user-facing prose. The sender
always includes `store`, because older receivers fall back to a built-in
App Store link without it: for `"ios"` it is MeowDisplay's own App Store
listing once one is configured (`AppStore.iOSAppID`), otherwise the project
page; for `"android"` it is the Google Play listing once one is configured
(`AppStore.androidPlayPackage`), otherwise the project page; for `"mac"` it
is the project page. A receiver opens `store` only if
it is an `https` link or its own configured listing, and otherwise
substitutes its own update link (`AppStore.resolveReceiverUpdateURL`), so
another app's listing is never opened. Receivers SHOULD surface it prominently and stop expecting video —
but MUST NOT depend on the video actually stopping: the official sender
currently keeps streaming after sending it and relies on the receiver to
block its own UI. At `pv` 3 this is only sent when
`hello.pv < welcome.min`, which never happens while `min` is 1; the
machinery exists so a future floor raise degrades into a clear message
instead of a silent failure.

### 6.5 Decode ceiling (`hello.maxEncodeWide` / `maxEncodeHigh`)

`hello.pixelsWide/High` sets the desktop size, and without further
information it also sets the stream size — but a big panel says nothing
about the decoder behind it. Measured end to end, H.264 hardware decode
stops below 5120 pixels wide on every Mac tested, current models
included: a 5K panel asking for a 5K H.264 stream gets a session the
receiver cannot sustain, which degrades confusingly instead of failing
cleanly.

Both fields are optional and additive (no `pv` bump). A receiver MAY
advertise the largest stream, in pixels, it can actually decode at
frame rate; a sender that understands the fields SHOULD keep the
desktop at the announced panel size and, when the stream it would
encode exceeds the ceiling, scale the stream down to fit inside it,
preserving aspect. A ceiling the stream already fits inside changes
nothing, and a receiver that omits the fields gets the previous
behavior (stream size follows the announced pixels and the sender's
quality setting). Derive advertised ceilings from measured playback: a
decode session that merely creates successfully proves nothing.

### 6.6 High-refresh streaming (`hello.maxFPS`, Streaming Profile)

`maxFPS` is optional and additive (no `pv` bump), exactly like
`maxEncodeWide`/`maxEncodeHigh` above. A receiver SHOULD advertise its
screen's actual maximum refresh rate (e.g. `UIScreen.maximumFramesPerSecond`
on iOS) — never a guess, and never simply 120 because the device model
*might* be ProMotion.

The sender picks a per-session effective frame rate (`StreamingFPSPolicy.
effectiveFPS`) from its local Streaming Profile setting (Efficiency /
Performance / Custom), this field, an optional receiver-enforced ceiling
(section 6.8), and the encoder-safe ceiling for the CURRENT final encode
pixel dimensions (`EncoderCapability.codecSafeFPS` — section 6.5's decode
ceiling changes what those dimensions are, so this is always computed
after it):

```
usableFPS = min(profile/customFPS, hello.maxFPS ?? 60, userMaxFPS ?? 120,
                encoderSafeFPS(encodeWidth, encodeHeight), 120)
```

`encoderSafeFPS(...)` is an ARBITRARY positive integer (e.g. `118`, `106`),
never quantized to a tier — the sender streams at the real computed value.
Only the receiver-enforced ceiling's PICKER (section 6.8) is restricted to
the fixed tier list `1/5/10/24/30/60/120`; an unenforced/automatic stream is
never floored to the next lower tier just because that is what the picker
would offer.

* **Efficiency** requests at most 60.
* **Performance** and **Custom "Auto"** request up to 120.
* **Custom** with a manual pick (30/60/90/120) requests that number.

#### Receiver-requested profile and priority

A receiver asks with `{"type":"streamingProfileRequest","profile":…,
"customFrameRate":…}` (pv ≥ 21) or `{"type":"streamingPriorityRequest",
"priority":…}`. The Mac is authoritative and these are Mac-wide settings:

* While the Mac's **Streaming Mode is Automatic** it applies a fixed policy
  (Performance, Auto priority), so a request is **not applied**: nothing is
  stored and no stream restarts. The Mac re-sends its state to the asking
  receiver.
* A request for what the Mac already uses is likewise not applied and
  restarts nothing.
* Otherwise the Mac stores it and rebuilds every session. `customFrameRate`
  only matters for the Custom profile: a request for another profile keeps
  the Mac's stored frame-rate pick.

The Mac reports `{"type":"streamingProfileState","profile":…}` after every
hello and after a declined request. A Mac with the issue #142 change also
sends two optional, additive keys (no `pv` bump; receivers ignore
unknown keys):

* `mode`: `"automatic"` or `"custom"`. A receiver SHOULD disable its profile,
  frame-rate and priority pickers while it is `"automatic"` and say why. When
  it is absent (older Mac), receivers keep their controls as before.
* `customFrameRate`: in Custom, the stored frame-rate pick
  (`auto`/`fps30`/`fps60`/`fps90`/`fps120`).

120 is a hard product ceiling for this milestone regardless of what a
receiver advertises or Custom requests. A receiver that omits `maxFPS`
(any pre-milestone install) gets the same safe-default treatment as a 60Hz
receiver — the sender never treats "unknown" as "unlimited." This field is
purely informational, like `maxEncodeWide`/`maxEncodeHigh`: it changes what
rate the sender *requests* from its own capture/encode pipeline, never
what the receiver promises to decode at (H.264 frames carry no inherent
rate requirement — any cadence decodes).

The encoder-safe ceiling exists because VideoToolbox's H.264 hardware
encoder has a real macroblock-rate throughput limit that a big-enough
`encodeWidth x encodeHeight x fps` product exceeds regardless of what
level/profile is configured — observed as `VTCompressionSessionEncodeFrame`
repeatedly emitting nil output instead of failing cleanly. The sender MUST
compute this from the actual final encode pixel size (post section 6.5
clamping), never from the desktop/virtual-display size or the aspect ratio
alone, and MUST NOT shrink the Extend desktop/virtual-display size just to
preserve a higher frame rate — it drops the rate instead.

### 6.7 Extend display shape (`extendShapeRequest` / `extendShapeState`)

Before `pv` 14, Extend's virtual display always inherited the receiver's own
physical panel aspect verbatim (`hello.pixelsWide/High` halved per axis).
`pv` 14 lets either end choose a Mac-like shape instead, with the Mac
remaining the authority that actually builds the virtual display.

Both messages carry the same fields (the first two are required, the third
is optional):

* `shape` (string): one of `"automatic"`, `"16:10"`, `"16:9"`, `"3:2"`,
  `"4:3"`, `"5:4"`, `"21:9"`, `"32:9"`, `"1:1"`. Senders MUST ignore a
  request with an unrecognized `shape` rather than treat it as fatal.
* `useFullDisplay` (bool): meaningful only when `shape` is `"automatic"`.
  `true` resolves to the receiver's own physical panel aspect (the pre-`pv`-14
  behavior); `false` (the default) resolves to a fixed 16:10. Ignored for
  every explicit ratio.
* `desktopSize` (string, optional): `"standard"`, `"larger"` or `"largest"`
  — how large text appears on the Extend desktop. The Mac publishes a
  smaller virtual desktop in points (factor 1.0 / 0.8 / 0.65 of the
  standard size, each axis rounded down to even); the capture is still
  2 x points, so macOS renders at 2x and only the pixel count drops. An
  absent or unrecognized value means `"standard"`. A Mac that supports it
  MUST include `desktopSize` in every `extendShapeState`; its presence is
  how a receiver learns the Mac supports it (no `pv` bump, no `welcome`
  feature), and a receiver MUST NOT offer a Desktop Size control until it has
  seen one. A peer that does not know the field ignores it. A request that
  omits `desktopSize` leaves the Mac's current Desktop Size unchanged.

**`extendShapeRequest`** (receiver -> Mac) asks the Mac to change the active
Extend shape. The Mac owns the transition exactly like
`displayModeRequest`: a failed/ignored request produces no reply, and a
change that succeeds is followed by a fresh `extendShapeState`, sent again
on every subsequent successful capture start so the receiver never infers
shape from stream dimensions. Receivers MUST NOT send this below `pv` 14.

**`extendShapeState`** (Mac -> receiver) reports the Mac's actual active
shape/Full-Display setting — after a Mac-originated change (e.g. its own
Settings UI), after honoring a receiver request, and on every newly
established session. A receiver MUST treat it as authoritative rather than
assuming its own request was honored verbatim. In particular, if a Desktop
Size change could not be applied and the Mac rolled back to the last usable
mode, `extendShapeState` reports the `desktopSize` actually in effect so the
receiver's picker snaps back.

Changing the resolved aspect changes the virtual display's **point**
dimensions only; the encoded stream is still separately subject to the
decode ceiling in section 6.5. Implementations SHOULD derive sensible pixel
dimensions from the receiver's own panel size rather than exposing an
arbitrary width x height editor — the official apps do not offer one.

### 6.8 Receiver-enforced maximum FPS (`maxFPSRequest` / `maxFPSState`)

`pv` 15 lets a receiver optionally enforce its OWN maximum frame rate,
independent of (and always narrower than) the Streaming Profile ceiling
in section 6.6 — e.g. capping an otherwise-120-capable session at 30 to
save battery on one specific device, without touching the Mac-wide
profile. This is a genuine capture/encode ceiling, not receiver-side
frame dropping: the sender asks ScreenCaptureKit/VideoToolbox for at most
this rate.

**`maxFPSRequest`** (receiver -> Mac) asks the Mac to change this peer's
enforcement. Fields: `enabled` (bool) and `maxFPS` (int, one of `1`, `5`,
`10`, `24`, `30`, `60`, `120`). The Mac owns the transition exactly like
`extendShapeRequest`: a failed/ignored request produces no reply, and a
change that succeeds is followed by a fresh `maxFPSState`. Receivers MUST
NOT send this below `pv` 15, and MUST NOT offer a value in their own picker
above what the Mac's last `maxFPSState.availableTiers` reported reachable.

**`maxFPSState`** (Mac -> receiver) reports the Mac's actual active
enforcement (`enabled`, `maxFPS`) plus enough of its last `effectiveFPS`
calculation for the receiver to render section 6.6's limitation text
without re-deriving `EncoderCapability` itself (which needs the encode
pixel dimensions a receiver never sees): `availableTiers` (the FPS values
currently selectable, already filtered by `hello.maxFPS` and the current
encoder-safe ceiling), `encoderSafeFPS`, `requestedFPS` (the profile's own
unclamped request), `effectiveFPS`, and `reason` (one of `"requested"`,
`"receiverCapability"`, `"encoderThroughput"`, `"userCeiling"` — which
constraint actually won). Re-sent on every successful capture start (same
pattern as `extendShapeState`), including a shape/resolution change, so a
receiver's limitation text updates on its own.

This preference is per-peer, stored keyed by the receiver's stable install
id — never mixed with Extend shape or TrustStore/security state. A
receiver below `pv` 15 gets no enforcement UI and no `maxFPSState`; the
Mac still applies the encoder-safe ceiling from section 6.6 regardless, so
an old receiver still gets a working (if unlabeled) stream.

### 6.9 Session invitations (`pv` 21)

Either endpoint may *initiate* a session, but roles never change: the
sender (the Mac) is always the video/audio source and the dialer (section
1); the receiver always consumes the stream and is the only side that
sends input. **Session initiator is not stream sender**, and **connection
approval is not input approval**: nothing here grants input — every
session still starts with input off, and `allowInputRequest` (pv 8/18)
remains the only way to turn it on.

* Receiver-initiated: the receiver's Connect is the existing connect
  request (Bonjour TXT `cr` token, or the authenticated knock on
  `remoteRequestPort`). The sender applies its own incoming policy before
  dialing: blocked → no dial; manual approval → dial, but hold capture
  until its user decides, and show its own prompt only once the dialed
  connection's `hello` has proved the pinned peer (a `cr` token and the
  rest of the TXT record are unauthenticated). A `cr` token carries no
  data and is published only for an explicit user action. The knock
  carries one frame on the already pinned connection, framed like the
  control channel: `{"type":"remoteConnectRequest","intent":"manual"}` or
  `"automatic"`. A receiver sends `manual` only while its user's explicit
  request for that sender is outstanding; its own automatic recovery sends
  `automatic`. The sender answers a knock on the route it came in on: one
  that arrived over a tunnel (Tailscale or another VPN) is dialed back at its
  source address first, ahead of a possibly stale Bonjour result (routing
  only; the dial-back is authenticated like any other). A knock with no frame (older receivers), a malformed frame
  or an unknown value is `automatic`, and an `automatic` knock is judged as
  a background attempt: it never raises a prompt on the sender. A desired
  mode travels as `hello.requestedMode` (`mirror` or `extend`, optional), sent
  only inside the authenticated session and only while the receiver's own
  request is outstanding (30 s). The sender uses it when auto-approving if
  it can enter that mode; with manual approval it is the prompt's default,
  and the sender's Allow & Mirror / Allow & Extend choice overrides it.
  Absent (older receivers, or no choice) means the sender's current mode.
  It is never stored with Always Allow.
* Sender-initiated: the sender dials as before, with the display mode its
  user chose.

**`sessionInvite`** (Mac -> receiver) is sent after `welcome` on every
`hello` from a pv 21+ receiver. Fields: `id` (string, unique per logical
session, reused unchanged across in-place reconnects and pipeline rebuilds
of the same session), `initiator` (`sender` or `receiver`), `intent`
(`manual` for an explicit user action, `automatic` for auto-connect,
auto-reconnect, or any re-send after the session was admitted), `mode`
(`mirror` or `extend`, the sender's intended mode — context only), and
`awaitingSender` (true while a receiver-initiated request still waits for
the sender's user). A sender MUST NOT create a virtual display, capture,
or send media for a pv 21+ receiver until it has answered `accepted`.

**`sessionInviteResponse`** (receiver -> Mac): `id` echoed and `result`,
one of `accepted`, `pending` (asking the user; a final answer follows),
`declined` (this attempt only, including a prompt timeout or a background
attempt that would have needed a prompt), `blocked` (this paired sender is
blocked), or `cancelled` (the receiver withdrew its own request). A
response whose `id` is not the current invitation MUST be ignored.
Receivers decide with this policy, keyed by the pinned peer identity:

| Per-peer policy | Global auto-allow | `intent: automatic` | `intent: manual` |
|---|---|---|---|
| Blocked | any | `blocked` | `blocked` |
| Always Allow | any | `accepted` | `accepted` |
| Default | on (default) | `accepted` | `accepted` |
| Default | off | `declined`, no prompt | `pending`, then the user's answer |

An invitation whose `id` this receiver already accepted from the same
peer, or a `receiver`-initiated invitation arriving shortly after its own
Connect, is accepted without a prompt (unless blocked). A receiver MUST NOT
present media before it accepts. After any refusal the sender ends the
session and does not retry automatically.

**`sessionInviteCancel`** (Mac -> receiver): the sender's user cancelled
the invitation or rejected the receiver's request; the receiver dismisses
any prompt for that `id`.

**Admission is per connection.** An authenticated connection is not an
admitted session. On every new connection (reconnect, route migration,
cable upgrade) the sender first checks the `hello` — on every route,
including USB: `id` must be the peer it dialed, and the certificate's key
must be that peer's current pin; otherwise it closes the connection. It
then re-sends the session's invitation (`intent: automatic` once the
session was ever admitted) and treats the connection as admitted only
after `accepted` arrives on that same connection; the receiver recognizes
the `id` and answers without a prompt. Until then the sender sends no
video, audio or cursor frames on it, starts no capture or virtual display
for it, and ignores every receiver message except `hello`, `ping`,
`stats`, `kf`, `sessionInviteResponse`, `sleeping`, `closing`,
`smartTouchProbe` (answered "not scrollable") and `audioRequest` (recorded
as a preference only); a `promoteInteractiveWake` is held until that
connection is admitted. A response read off an earlier connection never
admits a later one. The sender's own approval of a receiver-initiated
request, and any refusal, belong to the logical session and carry over.

**Input is granted per connection.** Admission never grants input. An
`allowInputState` grant applies only to the connection the
`allowInputRequest` arrived on: every new connection starts with input off
(the sender says so with `allowInputState` after its `hello`), and a
decision the Mac's owner makes for an earlier connection is ignored. The
receiver asks again with `allowInputRequest`.

Forget and Block are revocations on both ends: they end any prompt still
waiting for that peer, and a late answer to one neither admits the session
nor stores a policy. A receiver also drops its memory of invitations it
accepted from that peer, so a later invitation with the same `id` is
judged afresh.

A receiver declines an invitation (and closes a pre-21 sender) on a
connection whose certificate no longer resolves to a pinned peer, whatever
"Automatically Allow Connections" says. A receiver's Block also ends the
current connection when it is that sender's, and cancels that sender's
parked replacement connections. Withdrawing its own Connect request (for
example Cancel on Wake & Connect) removes the `cr` token and stops sending
`hello.requestedMode`; a sender that dials afterwards is judged by the
normal incoming policy.

Compatibility: a sender never sends `sessionInvite` below pv 21 and admits
such receivers as before. A receiver facing a pre-21 sender (known from
`welcome.pv`) admits it only if it would accept an `automatic` invitation
from that peer; otherwise it closes the connection, so an older sender
can never bypass the receiver's approval preference.

### 6.10 Window workspaces (`hello.ws`, `welcome.features`)

Additive and capability-gated: no `pv` bump. A receiver that can arrange
Mac windows sends `hello.ws` (its workspace version: `1`, or `2` with floating panes). A Mac
that offers it lists `"window"` in `welcome.features` (array of strings;
the Mac's user can turn it off in Displays settings). Neither side sends
any message below unless both are present; an older peer never sees them.
Every message here needs an admitted session (`SenderControlAuthority`):
window titles and stills are screen content.

**Mode.** `displayModeRequest` with `mode: "window"` asks for Window mode
for this device only; the Mac confirms with `displayModeState`
`mode: "window"`, sent only to receivers that sent `hello.ws`. Window is
never sent as `hello.requestedMode` (older Macs read only `mirror` /
`extend` there). A Mac in Window mode for a receiver without `ws` streams
Mirror instead. The video stream is unchanged: one H.264/HEVC stream whose
canvas is the receiver's panel (`hello.pixelsWide`/`pixelsHigh`); the Mac
composites the chosen windows into it. No virtual display is created and no
Mac window is moved, resized or put on another Space.

**Catalog.** `windowCatalogRequest` (optional `installed: true`) is answered
with `windowCatalog`:

* `host` — the Mac's install id;
* `windows` — at most 120 of `{id, gen, bundle, app, title, w, h, state, active, strip?}`;
  `state` is `visible` or `offscreen` (minimized, hidden or on another
  Space: such a window has no frames until it is back); `gen` is the
  window's identity generation in this session (a window id reused by
  another process is a new `gen`); `strip: true` — the window sits in
  Stage Manager's side strip: macOS pauses its capture there and only
  shows a tilted thumbnail, so it has no current picture until it is on
  the stage again (`w`/`h` are still the real window's);
* `apps` — running regular apps `{bundle, name, windows}`;
* `installed` — only when asked, and only by Macs before the full app list
  below: apps the receiver may ask to open `{bundle, name}`. Current Macs
  ignore the flag; receivers list apps to open from `appCatalog`.

MeowDisplay's own windows, system UI (Dock, menu bar, Stage Manager strip,
password and authentication prompts) and windows that opted out of capture
are never listed. `error` present: the Mac can't list windows now.

`windowThumbnailRequest {ids, max, icons}` (at most 24 ids, `max` 64–320
pixels wide, at most 32 bundle ids) is answered with one
`windowThumbnail {id, gen, jpeg}` per window and one `appIcon {bundle, png}`
per app. `stale: true` marks an older real picture (the window can't be
captured now); `unavailable: true` with `reason` (`offscreen`, `stageStrip`,
`failed`) means there is none. A window in Stage Manager's strip is never
answered with a screenshot of its strip thumbnail. Receivers bound
both before decoding (96 KiB base64; refuse images declaring more than 16
megapixels). Stills are requested only while the receiver's picker is open.

**Browsing in every mode.** `windowCatalogRequest`, `windowThumbnailRequest`,
`appCatalogRequest` and `appLaunch` are answered in Mirror, Extend and Window
mode alike (admitted session, `hello.ws`, Window mode allowed on the Mac), so a
receiver's switcher and search open over the desktop without changing the
mode. One identity ledger serves every mode: a window keeps its `gen` when the
receiver later switches to Window mode with it. `windowCatalog` also carries
`displays` `[{id, name, w, h, main, virtual}]`, plus optional, additive keys
(older receivers ignore them) describing the Mac's arrangement: `x`, `y` (frame
origin in global points, may be negative), `scale` (pixels per point; omitted
when unknown), `hz` (refresh rate, only when > 0), `mirrorOf` (display id this
one mirrors; omitted otherwise), `meow` (a MeowDisplay virtual display of any
session) and `own` (a virtual display of this session; implies `meow`). `meow`
and `own` come from the sender's display registry, never from names. Stills are queued in the order
asked (the latest request first; nothing is dropped while a batch runs) and a
fresh still is answered from the Mac's cache; a still that can't be taken now
is answered with the last real one and `stale: true`, or `unavailable: true`
with `reason` `offscreen` (minimized, hidden) or `failed`. `ids` may hold 48,
`max` is 64–640, `icons` 48, and optional `displays` (display ids) are
answered with `displayThumbnail {id, jpeg}` (MeowDisplay's own windows are
never in a display still). Receivers bound ordinary stills at 256 KiB base64.
A zoomed Overview may add `detail: {id, maxSide, region?}` with one real display
ID and a requested longest side of 960, 1280, or 1600 pixels. Deep zoom may
specify `region` as four ordered, integral edges from 0 to 64 of the display's
width and height. The Mac captures that region first in the same rate-limited
batch and echoes the requested side as `detail` and the edges as `detailRegion`
in its `displayThumbnail`. Detailed stills are bounded at 700,000 base64
characters and the sampled region's native pixel size. Older Macs ignore the
extra request field and continue sending the ordinary still.
`appCatalogRequest {rev?}` is answered with `appCatalog {rev, apps}` — every
launchable app the Mac finds (Spotlight's index of the app folders, a folder
scan when Spotlight is off), one per bundle id, Finder first, at most 900:
`{bundle, name, running?, windows?, used?}` (`used`: last-used time, seconds
since 1970) — or `{rev, same: true}` when the receiver's `rev` is current.
`appLaunch {bundle, reveal?}` needs the input grant, opens only an app the Mac
listed, never activates it (no focus change on the Mac) unless `reveal: true`
(the person's Show a Window on Mac: brought forward, so macOS sends an app
that's running without a window its reopen and it opens one), and is answered
with `appLaunchResult {bundle, ok, window?}`. `window: false`: the app was
already running with no on-screen window and still has none 1.5 s after a
background open (receivers stop waiting and offer Show a Window on Mac);
absent when unknown. Without the grant when it arrives it is
ignored (not answered); the grant is checked again right before the app
opens, and if it ended nothing opens and `ok` is false. Receivers ask for
`appCatalog` when a browser opens (the window picker, Stage Peek,
Launchpad), not on every catalog refresh. `windowAction` also takes
`minimize {window, gen}` (input grant; the real Mac window; never activates).
The Mac brings a tile's minimized or hidden window back only when the tile
first shows it that way; a window minimized later stays minimized until
`activate`.

**Display arrangement.** Optional and additive (no `pv` bump): offered only
when the Mac's `welcome.features` lists `displayArrange` (sent with the other
browsing features, so only while Window mode is allowed on the Mac). A receiver
edits the catalog's `displays` and asks the Mac to move them; the Mac changes
its arrangement only with public Quartz Display Services, never through System
Settings.

- Receiver → Mac: `displayArrangeRequest {req, origins, base}`. `origins`
  `[{id, x, y}]` are the new frame origins (global points, whole numbers) of
  the displays that move, with the main display at 0,0 (a receiver that moved
  the main display translates everything so it stays there). `base`
  `[{id, x, y, w, h}]` is every drawn display (mirror members folded into
  their primary) of the catalog the receiver edited. At most 16 entries each.
- Mac → receiver: `displayArrangeState {req, state, reason?, revertIn?}` with
  `state` one of `awaitingMacConfirm`, `applied` (`revertIn`: seconds, 15),
  `kept`, `reverted`, `denied` or `failed`.
- Receiver → Mac: `displayArrangeKeep {req}` (keep the applied arrangement) or
  `displayArrangeRevert {req}` (put the old one back now; before the Mac's
  owner answered it withdraws the request: `denied` `requested`).

The Mac acts on a request only from an admitted session with control (the
input grant; otherwise `denied` `control`) and one at a time across all
sessions (`denied` `busy`). `base` must match the Mac's current displays
exactly (`denied` `stale`), and the result must be valid against them:
whole-point origins within ±32768, no overlap, every display sharing an edge
with the rest, a mirror member never moved apart from its primary, and another
session's MeowDisplay screen never moved (`denied` with `invalidOrigin`,
`overlap`, `disconnected`, `mirrorMember`, `notMovable`, `unknownDisplay`,
`noMain`, `empty` or `malformed`). Then the Mac sends `awaitingMacConfirm` and
asks its owner in a prompt on the Mac (which device asks, what moves; Rearrange
/ Don't Allow, only real input on the Mac answers Rearrange). Don't Allow,
closing it or 60 s without an answer is `denied` (`declined`, `timeout`).
After Rearrange the Mac checks control and the displays again, applies the
origins for this login session only and reads the arrangement back: anything
macOS placed differently is undone and reported `failed` `notApplied`
(`configurationError` when macOS refused). Otherwise it sends `applied` with
`revertIn` 15. `displayArrangeKeep` within that time, with control, saves the
same arrangement permanently (`kept`). Revert, the timer, Keep without control
or after the displays changed, and the session ending all restore the previous
origins (`reverted` with `requested`, `timeout`, `control` or
`displaysChanged`; nothing is sent once the session is gone). A `reason` is at
most 32 characters; receivers show unknown ones as a generic failure. After
`kept` or `reverted` the receiver asks for `windowCatalog` again.

Ask Every Time is the default on the Mac. A Mac owner can approve this
operation in advance for one paired receiver's pinned public key. In that
case a valid request can go directly to `applied`. The current input grant,
paired key and display topology are rechecked before Apply and Keep. Withdrawing
preapproval ends a pending arrangement from that approval.

**Stage Peek with video off.** `welcome.workspaceFeatures` can include
`trackpadStagePeek` and `trackpadPeekText`. The latter allows a receiver
to require text-only catalog replies. Older peers keep reading `features`.
Requests for a window catalog, app catalog, app icon, app launch or window activation
carry a `trackpadStagePeek` UUID for that opening. A separate metadata-only
browser accepts them while video is off and the currently admitted connection
has control. Catalog replies echo the UUID. Text-only window records carry
window ID, generation, bundle, app name, and title. The receiver may request
installed app icons with a tagged `windowThumbnailRequest` whose window list
is empty. The sender only reads its icon list on this path and replies with
tagged `appIcon` messages. A receiver discards these replies from any other
opening or after it loses control.

**Trackpad tab in Window mode.** A receiver can add a local Trackpad tab when
the Mac advertises `workspaceTrackpad` in `welcome.workspaceFeatures`. The
tab never appears in the Mac’s workspace capture request. Its relative
pointer and scroll messages use `trackpadPoints: true` and
`workspaceTrackpad: true` to select desktop-relative input. The Mac rechecks
the session input grant, active Window mode, and desktop permissions for
these messages. The same marker permits the existing control-gated
`trackpadLayoutWatch` to run while Window video stays on.

**Extended display in Window mode.** `welcome.workspaceFeatures` can include
`workspaceExtendedDisplay`. An admitted receiver with control can ask for
`workspaceExtendedDisplayRequest {request, action, width?, height?, shape?,
size?}` in video-enabled Window mode. `request` is a UUID. `create` supplies
usable receiver dimensions in pixels, an Extend shape and a Desktop Size;
`remove` releases the session's added display. The Mac replies with
`workspaceExtendedDisplayState {request, status, display?, uuid?}` where `status`
is `ready`, `removed` or `unavailable`. The ready display becomes an ordinary
display-source tab after it appears in the catalog as a display owned by
that session. The monitor is released when the Window session ends.

**Tiles.** `workspaceRequest {tiles, focus?}` replaces this receiver's
workspace. Each tile: `id` (1–32 ASCII letters, digits, `-`, `_`), `host`,
normalized `x y w h` in the canvas (non-overlapping, inside it, at least
64×48 canvas pixels), `window` and `gen` from this session's catalog,
`follow` (`window`, or `app` to follow that app's frontmost window),
`rotation` (0/90/180/270, clockwise, presentation only) and `fit` (`fit`
letterboxes, `fill` crops evenly; never stretched). At most 9 tiles. Tiles
naming another `host` are ignored (they belong to that Mac's connection).
The Mac accepts a tile only for a window it listed to this session with
the same `gen`; anything else is rejected, never retargeted.

`workspaceState {host, tiles, active?, hostFocus, rejected, canvas, limit,
stageManager?, stageManagerControl?}`
reports what the Mac shows: per tile `{id, window, gen, state, app, bundle,
title, follow, rotation, fit, restore?}` (`restore`: see Fill Window on Mac
below) with `state` one of `live`, `waiting`,
`offscreen`, `closed`, `failed`, `limit` (paused by the Mac's capture
budget; the tile is kept). `active` is the tile keyboard input goes to;
`hostFocus` is `deliver`, `noActiveTile`, `hostFocusElsewhere` (another
app is frontmost on the Mac) or `otherWindowFocused`; keys are not
delivered unless it is `deliver`. `rejected` maps tile ids to `duplicate`,
`limit`, `geometry`, `tooSmall`, `overlap` or `unavailable`. `stageManager` is true while Stage Manager is on; `stageManagerControl` is
`ready` (the Mac can switch it: the owner made its two shortcuts), `setup`
(not yet, or they need setting up again so they leave the Mac's Dock alone:
the device explains where to set it up instead of offering Turn Off) or
`failed` (the Mac didn't make the last change, for a few seconds).

`workspaceFocus {tile, raise?}` makes a tile active (the Mac raises its window
when input is granted). `raise: false` (optional; older Macs ignore it and
raise) means the receiver chose the tile by arranging its own view (moving,
resizing, tucking or docking a float, fullscreen on the device, a zoom): the
Mac makes it the keyboard target but leaves its window, its app and Stage
Manager as they are. The window comes forward once, when the first key for
that tile arrives with the input grant (the key waits up to 0.25 s until the
window is really in front, and is dropped otherwise), or on a press in the
tile. Until then `workspaceState.hostFocus` reports `deliver` for it, since
typing will reach it. `windowAction {action}` needs this session's input
grant: `activate {window, gen}`, `launch {bundle}` (only an app the Mac
listed) and `close {window, gen}` (closes the real Mac window; receivers
send it only from its own explicit, confirmed action — removing a tile is
just a smaller `workspaceRequest`).

**Close Window from Stage Peek** (welcome feature `windowClose`, any
display mode): `windowClose {window, gen, req}` presses that listed
window's own close button through Accessibility — never Quit, never
activating the app or moving the window. Only for a window listed to this
session with the same `gen`. The Mac answers `windowCloseResult {window,
req, result}`: `closed`, `saveDialog` (the app asked about unsaved changes;
the owner answers on the Mac), `stillOpen`, `stale` (not that window any
more), `control` (no input grant: View Only cannot close), `accessibility`
(the Mac lacks the permission), `noButton` or `ambiguous` (more than one
window matched; nothing was pressed). A fresh `windowCatalog` follows.

**Display actions** (welcome feature `displayArrange`, the same entry as
display arrangement editing; Window mode allowed, admitted sessions): `displayIdentify {}` shows a label (the
display's position in the latest `windowCatalog` `displays`, main first,
and its name) on each listed Mac screen for about 3 s; at most one every
2 s; no control needed. `cursorToDisplay {id}` moves the Mac cursor to the
centre of a display from the latest listing; it needs control (checked
again right before the move), at most 4 per second; any other id, or a
display that moved since the listing, is ignored. Neither has a reply; the
cursor report shows the move. While a session is browsing, the Mac also
sends a fresh `windowCatalog` when its displays change (attached, removed,
rearranged or resized), so an overview never keeps an old arrangement.
Physical display entries can include a stable `uuid` for saved display panes
and tabs. A receiver resolves that UUID to the current listed display ID before
sending `workspaceRequest`. The request still uses the current numeric `display`
ID, and older senders and layouts can continue using the listed ID.

**Overview cursor** (same entry, `displayArrange`; sessions that pass the same
gates as `windowThumbnailRequest`: `hello.ws`, Window mode allowed, video on,
admitted, content not hidden, not paused). Receiver → Mac:
`overviewCursorWatch {on}` while the overview is open; the receiver sends
`on: true` when it opens, again every 60 s, and `on: false` when it closes.
While a watch is on the Mac sends `overviewCursor {x, y, d?}`: the Mac cursor
in global points (the coordinate space of `windowCatalog` `displays`, y down),
rounded to 0.1, and `d`, the id of the listed display it is on (left out when
on none). At most 10 per second and only when `x`, `y` or `d` changed since the
last one; the first one follows the watch at once. The watch ends on `on: false`,
on disconnect, when the session is paused, Video Off, or not admitted, when the
Mac's content is hidden (lock, Privacy Shield), and 120 s after the last
`on: true`. A receiver ignores a message with a missing or non-finite `x` or
`y`, and reads a missing or invalid `d` as "no display". Neither message
has a reply and neither needs control.

**Fill Window on Mac / Restore Previous Size on Mac** (welcome feature
`windowFrame`, listed only while Window mode is allowed; Window mode only).
The only messages that change the size of a real Mac window. Receivers send
them only from a window pane's own explicit menu items, never from a gesture,
a pane or float resize, a zoom or Fullscreen on This Device, and label them
"… on Mac" (the pane's own Fill/Show Whole Window only changes how the device
draws the picture). Receiver → Mac:
`{"type":"windowFrame","op":"fill"|"restore","window":ID,"gen":G,"req":N}`.
Mac → receiver, always (also when it does nothing):
`{"type":"windowFrameResult","op":…,"window":ID,"req":N,"result":R,"restorable":Bool}`.

`fill` sets that one window's Accessibility position and size to the usable
area of the display it overlaps most (below the menu bar, clear of the Dock,
and clear of Stage Manager's strip when its items are on that display) — not
macOS full screen: no new Space, no green button, no Window menu, no key
shortcut, no AXRaise, no activation, and AXFullScreen is never written.
`restore` puts back the frame the window had before the last `fill` from
any device, only while the window is still exactly where that `fill` left it.

The Mac acts only when all of these hold: the session is admitted and has
control (Allow Input on, a grant for this connection, capture allows input),
checked when the message arrives and again, without side effects, right
before the first write (also not while the Privacy Shield asks for the
password or Mission Control is open); the window is listed to this session
with that `gen`, shown in one of this receiver's panes, on screen, not in
Stage Manager's strip; the window server still lists that id for the same
app (pid), as a normal on-screen window, with no other on-screen window of
that app at the same bounds; exactly one standard Accessibility window of
that app has those bounds (±2 points) and the listed title (exactly, when
the listing has one); it isn't in full screen or minimized, and its position
and size are settable. After writing, the Mac reads the frame back every
0.1 s for up to 0.6 s until it settles and the window server reports the same
bounds for that id; only then does it report success. If Accessibility
changed but the window server's window didn't, the element is put back and
the answer is `ambiguous`.

R is one of `filled`, `limited` (resized, but the app kept its own size
limits; restorable), `alreadyFilled` (nothing moved), `restored`,
`nothingToRestore`, `changed` (moved or resized on the Mac since `fill`;
nothing moved and the old size is forgotten), `displayChanged` (less than
half of the old frame is on a connected display; nothing moved), `stale`,
`ambiguous`, `notResizable`, `fullScreen`, `offscreen` (minimized, hidden or
on another Space), `stageStrip`, `missionControl`, `privacyShield`,
`control` (no control: nothing was attempted), `accessibility` or `failed`.
`restorable` says whether a `restore` would be tried now. While a restorable
frame is kept, that window's `workspaceState` tile carries `restore: true`.
The Mac keeps at most 64 frames, in memory only, per window id and owner pid,
and forgets one when the window closes, its id passes to another app, or a
listing shows it moved since. Receivers show the outcome briefly and treat no
answer within 8 s as failed.

**Input.** Unchanged messages, canvas coordinates. The Mac maps a point to
the tile under it, through that tile's fit and rotation, to the window. A
press binds to its tile until release (a drag never crosses into another
window). Hover moves the Mac pointer only over the active tile; elsewhere
the receiver's own pointer moves alone. Scroll goes to the window under the
pointer when that window is frontmost there. A press, scroll or hover where
another window covers the target sends nothing. A press on a tile that
isn't active activates its window first, then delivers that same press
once. Keyboard input goes only to the active tile, and only while the Mac
really has that window's app in front (`hostFocus`). Changing a tile's
window releases held buttons and keys. `cursor` positions are in canvas
coordinates (hidden when the Mac pointer is over no tile's window). A
visible Window-mode `cursor` also carries the pane under it: `kx`, `ky`
(one Mac point there, normalized to the canvas width and height — the
pane's Fit/Fill and zoom) and `r` (the pane's rotation in degrees). The
canvas isn't the Mac display's shape, so a receiver sizes the sprite as
`cursorImg.pw × kx` by `cursorImg.ph × ky` of the picture and turns it by
`r` about its hotspot, instead of using `nw`/`nh` (which would stretch it).
Receivers may bound the drawn size so it stays visible; its shape is kept.

**Floating panes** (`hello.ws` 2, welcome feature `windowFloat`). Additive:
no `pv` bump and no new message. A receiver that can show panes floating over
the others sends `hello.ws: 2` (a version-1 Mac reads any `ws` as "speaks
workspaces"); a Mac that accepts them adds `"windowFloat"` to
`welcome.features` next to `"window"` (only while Window mode is allowed).
Only when both are present may a `workspaceRequest` tile carry
`layer: "float"` and `z` (an integer, 0 at the back). Everything else about
the tile is unchanged: the same `id`, `host`, `window`/`gen`, `x y w h`
inside the canvas, minimum size, `rotation`, `fit` and `zoom`, and the same
9-tile limit (floats count). Tiled panes still may not overlap each other;
a float may overlap anything. A Mac that hasn't seen `ws` 2 ignores `layer`
and `z` and validates exactly as before (an overlapping float is rejected
as `overlap`), so a ws-1 receiver such as Android 2.0 sees no change, and a
receiver must not send `layer` to a Mac without `windowFloat`.

The Mac draws the tiled panes first, then the floats back to front by `z`
(ties in request order), and maps input the same way round: a point goes to
the frontmost float that contains it, else to the tiled pane there. A pane a
float covers is never reached through the float, and the Mac's cursor isn't
drawn on a float where it is over a covered pane's window. A tile keeps its
capture (no restart) while it moves, resizes, changes `z` or switches
between tiled and floating, as long as its `id` and window stay the same.
A tiled pane at least 90% covered by floats is captured at 2 fps; a visible
float is captured at no less than 15 fps. `workspaceState` echoes
`layer: "float"` and `z` on the floats it accepted. A float the receiver has
tucked to an edge or hidden is simply left out of the request: hiding is
local, and nothing here closes, minimizes or moves a Mac window
(`windowAction`, `windowClose` and `windowFrame` stay limited to the
receiver's explicit, confirmed menu items). Arranging floats never brings a window forward on the
Mac either: the receiver sends `workspaceFocus` with `raise: false`. Floats are panes: an admitted session, the input grant and View
Only apply to them unchanged.

**Lifted floats** (welcome feature `floatLift`, additive, no `pv` bump). A
Mac that lists `"floatLift"` next to `"windowFloat"` accepts `lift: true` on
a float tile: while a finger moves or resizes that float the receiver draws
it itself (from the tile's whole-source still, `workspaceBackdrop`, with the
tile's own `fit`, `zoom` and `rotation` at its current size), and the Mac
leaves it out of the picture and out of input mapping (a point there goes to
the float behind it or the tiled pane) and doesn't count it as covering a
pane. Its capture keeps running (same assignment, no restart), so it is drawn
again in the next frame after the receiver sends it without `lift`. Dropping
`lift` changes the tile's `view` epoch; the receiver keeps drawing its own
copy until `workspaceView` echoes that epoch (plus a moment for the frame to
arrive, at most about a second), so the float is never on screen twice and
never missing. `lift` on a tiled pane, or from a receiver that hasn't sent
`hello.ws` 2, is ignored. `workspaceState` echoes `lift: true` on a lifted
float. A receiver never sends `lift` to a Mac without `floatLift`; there the
Mac keeps drawing a moving float a moment behind the finger, as before.

**Overview pane** (welcome feature `overviewPane`, additive, no `pv` bump). A
tile sent with `"overview": true` and neither `window` nor `display` shows
every Mac display (except MeowDisplay's own virtual displays and mirrors)
where it sits in the Mac's arrangement, each from its own live display
capture at the pixels it covers in the pane. At most one per layout (a second
is `duplicateWindow`); with no listed display it is `unavailable`, as it is
on a Mac without the feature (no `window`). Overview stays upright and uses
the pane's `fit` and `zoom` fields. The entire arrangement is the source,
with a zoom range of 0.7 to 8 and its centre normalized to the arrangement
bounds. Manual pan can expose empty canvas. Pointer motion may move the
live view to keep the cursor in view. `workspaceState` echoes `overview: true`,
the applied camera as `zoom: [scale, cx, cy]`, and the accepted request's
`view` epoch for newer senders. Input
while the pane is focused: `pointer` `moveRelative` moves the real cursor by
`dx`/`dy` canvas pixels divided by the camera's scale, across displays and
kept on one (a gap lands on the nearest display); `down`/`up` click at the
cursor; `scroll` scrolls at the cursor, 2 canvas pixels per point at every
zoom; an absolute touch lands on the display under it. The captures leave the
cursor out; the cursor placement maps the real cursor into the focused
Overview pane, so the receiver draws it there once. A receiver never sends
`overview` to a Mac without `overviewPane`.

Saved layouts (`WorkspaceLayoutRecord`, shared with Android's vectors) stay
`schema` 3 and byte-identical while a layout has no floats. A layout with
floats is `schema` 4 and adds `floats: [{tile, x, y, w, h, tuck?,
offset?}]` (back to front; `tuck` is `left`, `right`, `top` or `bottom` with
`offset` where its strip is along that edge, 0–1 from its top or left end;
`x`, `y`, `w`, `h` are where it comes back to, flush with that edge at its own
size). A reader that doesn't know a `tuck` value (builds from before `top` and
`bottom`) shows that float untucked there; tucks are receiver-local
and never reach the Mac (a tucked float is left out of the request). Its
`tree` and `tiles` are as before, so a reader that ignores `floats` keeps the
tiled arrangement and drops the floating tiles (nothing in its tree refers to
them).

### 6.11 Text caret (`keyboardState` / `textCaret`)

Optional and additive: no `pv` bump. It lets a receiver keep the line being
typed into above its on-screen keyboard (Zoom While Typing) wherever the
display is focused.

* **Capability.** A sender that can follow the focused text caret lists
  `"textCaret"` in `welcome.features` (next to `"window"`, 6.10). A receiver
  sends `keyboardState` only to a sender that did, and a peer that does not
  know either type ignores it.
* **`keyboardState`** (receiver to sender): `{"type":"keyboardState","open":true}`.
  `open` is whether the receiver's on-screen keyboard is up. The sender reads
  the caret only while it is `true`, only for a session that has input granted
  (6.1 `allowInputState`), and stops when the keyboard closes, the grant is
  revoked or the connection ends. A receiver sends the closing `false`
  whenever it sent the opening `true`.
* **`textCaret`** (sender to receiver):
  `{"type":"textCaret","v":1,"x":0.4123,"y":0.5,"w":0.002,"h":0.018,"s":12}`.
  `x`, `y`, `w`, `h` are the caret's rectangle normalized to what this
  receiver is shown, top-left origin, the same space as `touch.x/y` (section
  7): the streamed display, or in Window mode the workspace canvas through
  the tile being typed into. `v` `0` (with no `x`/`y`) means no caret is
  known: no Accessibility permission, no focused text field, a password field,
  an app that exposes none, or a caret on another display or in another
  window. `s` is a sequence number; a receiver drops a frame that is not newer
  than the last, like `cursor`, and resets at every connection. The sender
  rate-limits to ten a second at most and sends only on change.
* **Privacy.** Only a rectangle crosses the wire: never the text, its length,
  the field's name or its position within it.
* **Receiver behavior.** With the keyboard up, a usable caret (finite, on the
  display) replaces the last touch as the typing focus, on both axes; none
  falls back to the touch. The picture moves only when the caret leaves a
  comfortable inner region of the keyboard-free area, and the receiver forgets
  the caret when the keyboard closes. The shared test vectors are in
  `fixtures/viewport/caret-vectors.json`.

### 6.12 Remote Finder (`filesRequest` / `files`)

Optional and additive: no `pv` bump. A receiver browses, previews, downloads
and — only when the Mac owner allows it — uploads and changes files on the
Mac, on its own screen.

* **Capability.** A sender that can answer lists `"files"` in
  `welcome.features`. A receiver sends `filesRequest` only to such a sender;
  a peer that doesn't know the types ignores them.
* **Grants (sender).** Answered only for an admitted, unpaused session, with
  the Mac's Files switch on (off by default). Each paired device (by its
  authenticated install id, never its name or address) has a policy: *ask*
  (default), *always* or *block*; a *scope*: the folders the owner approved
  (in the home folder, never `~/Library`, or on a mounted volume) or *all
  accessible* files (the home folder and mounted volumes, only what macOS
  lets the Mac app read; never other users, `~/Library` or credential
  dot-folders); and *capabilities*: `browse` (list, search, thumbnails,
  in-app previews), `download` (save or share a copy), `upload` (files,
  folders, new folders), `modify` (rename, move, copy, duplicate, compress,
  expand, put back) and `delete` (move to the Trash). With *ask*, the first
  `state` request of a connection shows the owner's prompt (Not Now, Allow
  This Session, Always Allow Approved Folders, All Files…); every other op
  before the answer gets `asking`. A prompt grants `browse` + `download`.
  More is asked for with `requestAccess`. Every request is checked again
  against the switch and the live policy: *block* refuses at once, turning
  *always* off makes the session ask again (`revoked`), and the owner's
  Revoke ends the grant and every transfer. The policy is never widened
  while any device controls the Mac; Forget removes it. Files access and
  control are independent.
* **Paths.** A request names a `root` (an opaque id from `state`) and a
  `path` (array of names below it). The sender rejects `.`, `..`,
  separators, `:` and hidden names (unless the policy shows hidden files),
  resolves symlinks and answers only if the result stays inside that root
  and outside protected locations. Destinations of uploads, copies and
  moves are checked the same way.
* **`filesRequest`** (receiver to sender): `{"type":"filesRequest","op":…,"req":7,…}`.
  `req` is echoed in the reply. Ops (capability needed):
  * `state`: whether browsing is possible, the roots and the grant.
  * `list` (`root`, `path`), `search` (`root`, `path`, `q` ≤ 100 chars),
    `preview` (`root`, `path`, optional `max` side ≤ 1600), `thumbs`
    (`root`, `path`, `names` ≤ 48, optional `max` ≤ 256), `info` (`root`,
    `path`), `openWithApps` (`root`, `path`): browse.
  * `open` (`root`, `path`, optional `with` bundle id): browse, and the input
    grant (6.1 `allowInputState`), else error `control`.
  * `requestAccess` (`caps: [..]`): asks the owner for more capabilities.
  * `download` (`root`, `path`, `purpose`: `view` or `save`): opens a file
    for reading — `view` (shown inside the receiver app) needs browse, `save`
    (saved, shared or copied out) needs download. Then `read` (`x`, `o`
    offset, `n` ≤ 1 MiB) for each range, paced by the receiver, and `close`
    (`x`). At most 6 open; idle ones close after 120 s. The capability is
    checked on every `read`.
  * `uploadBegin` (`root`, `path` folder, `name`, `size`, `conflict`:
    `ask` | `rename` | `replace` | `skip`, optional `sha` hex prefix ≥ 16 of
    the file's SHA-256, `mod`): upload; `replace` also needs delete. Then
    `uploadData` (`x`, `o`, `d` base64 of ≤ 22000 bytes so each message
    stays under the control limit; the Mac refuses parts over 96 KiB; in
    order, a window of acknowledged parts) and
    `uploadEnd` (`x`, optional `sha`, checked like the one at the start), or
    `uploadCancel` (`x`). At most 4 at once.
  * `mkdir` (`root`, `path`, `name`, `conflict`; `skip` uses an existing
    folder): upload.
  * `rename` (`root`, `path`, `name`), `copy` / `move` (`root`, `path`,
    `toRoot`, `toPath` folder, `conflict`), `duplicate` (`root`, `path`),
    `zip` (`root`, `path` folder, `names`), `unzip` (`root`, `path`),
    `putBack` (`token`): modify; `replace` also needs delete.
  * `trash` (`root`, `path`): delete.
* **`files`** (sender to receiver): `{"type":"files","op":…,"req":7,"ok":true,…}`.
  * `state`: `state` is `off`, `asking`, `denied`, `noFolders`, `ready` or
    `revoked`; `ready` carries `roots: [{id, name}]` and `grant: {duration:
    session|always, scope, caps, hidden}`. Sent again when the owner answers.
  * `list`: `root`, `path`, `entries`, optional `truncated`. An entry is
    `{name, dir, kind, size?, mod?, made?, hidden?, ro?}`: `kind` is
    `folder`, `app`, `image`, `video`, `audio`, `pdf`, `archive`, `text`,
    `document` or `file`; `size` in bytes for files; dates in Unix seconds;
    `ro` when the Mac can't write it.
  * `search`: `root`, `q`, `entries` (each with `in`, the folder path below
    the root), `complete`.
  * `preview`: `root`, `path`, then `text` (+ `truncated`) or `jpeg` (base64)
    with `w`, `h` (in parts, 6.14, when long).
  * `thumb`: `root`, `path`, `name`, then `jpeg`, `w`, `h` or `ok:false`.
  * `download`: `x`, `size`, `name`, `mod`, `uti`, `mime`. Each `read` is
    answered by `data` messages (`x`, `o`, `d` base64 of ≤ 22000 bytes, each
    under the control limit) and then `read` (`x`, `o`, `n`, `sha`: the
    first 16 hex digits of the range's SHA-256). A file that changes while
    open (size, date or inode) fails with `changed`.
  * `uploadBegin`: `x` and the `name` it will get, or `skipped`; error
    `exists` carries `suggest`. `uploadAck` (`x`, `o` bytes written) answers
    each `uploadData`. `uploadEnd`: the final `name`. The file is written to
    a hidden temporary file in the destination folder and moved into place
    only when its size (and digest, if given) match; another item that
    appeared meanwhile is kept (the upload gets a new name). A replaced item
    goes to the Trash.
  * `mkdir`, `rename`, `copy`, `move`, `duplicate`, `zip`, `unzip`,
    `putBack`: the resulting `name` (or `skipped`). `trash`: a `token` for
    `putBack` (this session only). `info`: `info {name, kind, size, items?,
    made, mod, used, perm, owner, writable, locked, cloud?}`.
    `openWithApps`: `apps [{bundle, name, default}]`. `requestAccess`: `ok`.
  * Errors: `ok:false` with `error` `off`, `asking`, `denied`, `revoked`,
    `notAllowed` (with `need`, the missing capability), `notFound`,
    `permission` (macOS refused this app), `control`, `badQuery`,
    `noPreview`, `exists`, `noSpace`, `tooLarge`, `busy`, `changed`,
    `digest`, `short`, `badRange`, `intoItself`, `readOnly`, `failed` or
    `unsupported`.
* **Never.** No Finder windows on the Mac, no change of display mode or
  focus, nothing deleted outright (only the Trash), nothing overwritten
  without an explicit `replace`, no network file server.

### 6.13 Pane menus (`menuRequest` / `menu` / `menuPress` / `menuResult`)

Optional and additive: no `pv` bump. In Window mode a receiver can show the menus of the app a
pane shows (File, Edit, …) and press their items, since the Mac's own menu bar only shows the
frontmost app.

* **Capability.** A sender that can answer lists `"menus"` in `welcome.features` (with
  `"window"`, 6.10).
* **Gates (sender).** Window mode only, and only for a session with the input grant (6.1
  `allowInputState`): both reading and pressing are control features (an Open Recent submenu
  lists file names). Without it the reply is the error `control`. Never the Apple menu (index 0
  of the menu bar): its items are the system's.
* **`menuRequest`** (receiver to sender): `{"type":"menuRequest","tile":"w1","path":[],"req":3}`.
  `path` `[]` asks for the menu bar's titles; `[i]` for the items of the menu at index `i`;
  `[i, j]` for the submenu of item `j`; at most 3 steps. Indices are the Accessibility children
  indices the sender sent, separators included.
* **`menu`** (sender to receiver): `{"type":"menu","ok":true,"tile":"w1","path":[2],"app":"Zed","req":3,"items":[…]}`.
  An item is `{"i":0,"t":"New File","key":"⌘N"}`, with `on:false` when disabled, `mark:true` when
  checked, `sub:true` when it opens a submenu, or `{"i":1,"sep":true}`. At most 24 titles and 120
  items a level. Errors (`ok:false`, `error`): `control`, `accessibility` (the Mac app lacks the
  permission), `notFound` (no such pane or a desktop pane), `unavailable` (the app exposes no
  menus).
* **`menuPress`** (receiver to sender): `{"type":"menuPress","tile":"w1","path":[2,0],"titles":["File","New File"],"req":4}`.
  `titles` repeats the title at every step; the sender presses only if each still matches, so a
  menu that changed meanwhile is never pressed. Like a click in that pane, the pane's window
  comes to the front first, then the item gets the Accessibility press action.
* **`menuResult`** (sender to receiver): `{"type":"menuResult","ok":true,"req":4}`, or
  `ok:false` with `error` `control`, `notFound` or `changed`.

### 6.14 Large control messages (`hello.chunks`, `chunk`)

Section 4 caps every control frame below 32768 bytes, and receivers drop a
longer one. Some Mac answers are longer: a Remote Finder preview (6.12), a
window or display still and a pane's whole-source still (6.10). A receiver
that reassembles parts says so in its hello:

```json
{ "type": "hello", "chunks": 1, ... }
```

To such a receiver the Mac sends a control message of 32000 bytes or more
(its UTF-8 JSON) as ordered parts on the same channel; to any other receiver
it doesn't send it at all (it would be dropped). Each part is an ordinary
control message well under the limit:

```json
{ "type": "chunk", "id": 17, "i": 0, "n": 24, "len": 520113, "sha": "3f0c…16 hex", "d": "<base64 of ≤ 22000 bytes>" }
{ "type": "chunk", "id": 17, "i": 1, "n": 24, "d": "…" }
```

* `id` names one message (the Mac's counter); `i` counts from 0 to `n - 1`.
  Only part 0 carries `len` (the whole message's byte length) and `sha`
  (the first 16 hex digits of its SHA-256).
* The concatenated `d` bytes are the original JSON message, which the
  receiver handles exactly as if it had arrived in one frame. A reassembled
  message is never itself a `chunk`.
* Other control messages may come between the parts of one message, and
  parts of up to 4 messages may interleave; the parts of one message arrive
  in order.

The receiver bounds what it holds and abandons a message, silently, on: a
missing or repeated part, `len` above 4 MiB, more bytes than `len`, a
digest mismatch, a part 0 that isn't valid, or no part for 15 seconds. A
fifth message in progress evicts the oldest. An abandoned message is simply
lost: every feature that asks for one of these answers already times out
and can ask again. Vectors: `fixtures/receiver-protocol/control-chunks.json`.

### 6.15 Unified Clipboard (`clip`)

Optional and additive: no `pv` bump. Copy on the Mac and paste on a
connected iPhone, iPad or Android device, and the other way round. The Mac is
the hub: devices talk only to the Mac, and the Mac relays between them.

* **Capability.** A sender that takes part lists `"clipboard"` in
  `welcome.features`. Every message is `{"type":"clip","op":…}`; a peer that
  doesn't know the type ignores it.
* **Off by default, on both sides.** The Mac's Clipboard switch is off until
  the owner turns it on, and each device sends `join` with `on: true` only
  after the person turns it on there. Demo sessions never join.
* **Grants (sender).** Per paired device, by its authenticated install id
  (never its name or address): *ask* (default), *always* or *block*, plus a
  direction (both, Mac to device, device to Mac) that can only narrow what
  the device asked for. With *ask*, a device's first `join` shows the owner's
  prompt (Not Now, Allow This Session, Always Allow). Clipboard grants are
  separate from input control and from Remote Finder (6.12): neither implies
  the other. Pause stops every copy at once; Revoke and Block end the grant
  and every transfer for that device.

#### Messages

```json
{ "type": "clip", "op": "join", "on": true, "dir": "both", "types": "all", "files": true, "max": 10000000, "seen": { "<origin>": 4 } }
{ "type": "clip", "op": "leave" }
{ "type": "clip", "op": "state", "state": "ready", "toDevice": true, "toMac": true, "types": "all", "files": true, "max": 10000000, "duration": "session", "macRead": "default", "seen": { "<origin>": 9 } }
```

* `join` (device → Mac): what the person chose here (`dir` both / toDevice /
  toMac; `types` text / all; `files`; `max`, the automatic-transfer limit in
  bytes, one of 1, 10, 50 or 200 MB) and `seen`, the newest sequence number it
  has seen from each origin. Sent again whenever a setting changes.
* `state` (Mac → device): `off` (switch off on the Mac), `idle` (off on the
  device), `asking`, `denied`, `paused`, `revoked` or `ready`. Only `ready`
  carries the effective `toDevice` / `toMac` / `types` / `files` / `max`,
  `duration` (`session` or `always`), `macRead` (whether macOS lets
  MeowDisplay read the Mac's pasteboard: `default`, `ask`, `allowed`,
  `denied`) and the Mac's `seen`.

#### Events and ordering

Each genuine copy is one `event`, named by its origin (the device's
authenticated install id, or the Mac's) and that origin's own sequence number
`s`, which only increases:

```json
{ "type": "clip", "op": "event", "o": "<origin>", "s": 12, "lc": 40, "vv": { "<other origin>": 7 }, "ch": "<16 hex>", "at": 1793000000,
  "items": [ { "reps": [ { "t": "text", "n": 11, "h": "<16 hex>", "d": "<base64>" }, { "t": "png", "n": 812345, "h": "<16 hex>", "b": 0 } ] } ],
  "files": [ { "p": ["Folder"], "n": 0, "dir": true }, { "p": ["Folder", "a.pdf"], "n": 20480, "b": 1 } ] }
```

* `lc` is a Lamport counter and `vv` the causal context: the newest event the
  origin had seen from every other origin when it copied. `ch` hashes the
  content, so copying what is already the shared clipboard makes no event.
  `at` is informational and never used for ordering. `s`, `lc` and every `vv`
  value are at most 2^53; an event with a larger one is dropped (the Apple
  apps; the same bound applies to `seen` in `join`).
* `items` are the copied items, each with up to 6 representations: `t` one of
  `text`, `url`, `html`, `rtf`, `png`, `jpeg` (unknown kinds are skipped),
  `n` its size, `h` the first 16 hex digits of its SHA-256, and either the
  bytes inline in `d` (at most 16 000 raw bytes across one event, so every
  frame stays under the 32 KB control limit) or a blob number `b` to fetch.
  `files` lists copied files and folders by relative path (`p`, every name
  validated: no separators, `.` or `..`), never a local path.
* **Ordering, the same on every platform** (vectors in
  `fixtures/clipboard/vectors.json`): an event whose context includes the
  current one is newer and wins; one the current already includes is older
  and is dropped; two that never saw each other are concurrent, and the
  higher `lc` wins (ties: the larger origin), with the loser kept as an
  alternative the person can choose. Applying a remote event never creates an
  event, nothing goes back to its origin, and `join`'s `seen` only marks
  events as seen, so a reconnect is never a copy.
* **The Mac's checks.** A device may send only events whose origin is its own
  install id; context claims about other origins are clamped to what the Mac
  has seen; a `join`'s `seen` is trusted only for the device's own origin.
  Declared sizes are capped at parse (200 MB per representation, 1 TiB per
  file). Events from a device without `toMac`, or while paused, are dropped.
  An event is relayed to every other ready device that allows it, never back
  to its origin and never to a device that isn't paired, joined and granted.

#### Fetching larger data

```json
{ "type": "clip", "op": "read", "req": 3, "o": "<origin>", "s": 12, "b": 0, "off": 0, "n": 262144 }
{ "type": "clip", "op": "data", "req": 3, "off": 0, "d": "<base64 of ≤ 22000 bytes>" }
{ "type": "clip", "op": "readEnd", "req": 3, "off": 0, "n": 262144, "sha": "<16 hex of this range>" }
{ "type": "clip", "op": "readEnd", "req": 3, "error": "gone" }
```

Either side asks the side that announced the event for a blob range (at most
256 KiB per `read`), receives it in ordered `data` parts and a `readEnd` with
the range's digest, and asks for the next range. The asker accepts no more
bytes than it asked for, checks every range digest and the whole
representation's `h`, and applies the event only if it is still the shared
clipboard when the fetch completes. Errors: `gone` (replaced or no longer
served), `denied`, `changed` (a file changed on the Mac since it was
copied), `badRange`, `permission`. Representations are fetched automatically
up to the smaller of the two sides' `max`; copied files are listed at once
but fetched only when the person asks (Save or Share on a device; Get Files
on the Mac), keeping their folder structure.

#### Platform rules

* **Mac.** MeowDisplay watches the pasteboard's change count (no content
  read) only while a device is ready, and reads the content only after a
  change. On macOS 15.4 and later, macOS may ask the owner before
  MeowDisplay reads the pasteboard (`macRead`). Items marked concealed,
  transient or auto-generated (the nspasteboard.org markers, which many
  password managers set) are never sent. Writes are for this Mac only
  (`currentHostOnly`, so they don't continue to Universal Clipboard) and
  carry MeowDisplay's own marker, so they're never sent back as new copies.
  Received files are staged with the quarantine attribute and removed when
  replaced, revoked or the app quits.
* **iOS and iPadOS.** The clipboard is read only while MeowDisplay is in
  front: through the system Paste button (which never asks), or
  automatically when the app returns to the front if the person turned on
  Send Copies Automatically (iOS asks before each read unless they chose
  Allow in Settings). Writes are local-only (no Universal Clipboard).
* **Android.** Android lets an app read the clipboard only while it has
  focus, and shows a notice when it does. Copies whose description has
  `EXTRA_IS_SENSITIVE` are never read for sending. Writes carry
  `EXTRA_IS_REMOTE_DEVICE` and MeowDisplay's marker; images are shared as
  read-only content URIs from the app's own cache.
* Detection of passwords and other private items depends on the app that
  copied them marking them; it is never guaranteed. No platform keeps a
  history: content is held only until it is replaced, and is never logged.

## 7. Coordinate spaces and units

The most common third-party bug is a unit mismatch, so here is every space
in one table. "Video space" is the decoded video image; its pixel size
comes from the SPS (section 5.2), and it always fills the receiver's
display area (the receiver letterboxes/scales as it sees fit; input is
normalized against the video, not the screen, so this never affects the
sender).

| What | Space | Units | Origin / sign |
|---|---|---|---|
| `hello.pixelsWide/High` | physical panel | pixels | current orientation |
| `hello.scale` | none | UI scale factor | n/a |
| `touch.x/y`, `pencil.x/y`, `proximity.x/y` | video | normalized 0..1 | top-left, x right, y down |
| `scroll.dx/dy` | video | **pixels** (not normalized) | natural-scrolling sign |
| `cursor.x/y` | video | normalized 0..1 | top-left |
| `cursorImg.nw/nh` | display | normalized to display width/height | n/a |
| `cursorImg.ax/ay` | sprite | normalized to sprite width/height | top-left of sprite |
| `pencil.azimuth/altitude/rotation` | physical | radians | altitude pi/2 = perpendicular |
| `ping.t`, `pong.t/mt`, telemetry `cap`/`snd`, `touch.t` | wall clock | ms since Unix epoch | see 8.1 for whose clock |

## 8. Time and liveness

### 8.1 Clock synchronization

The receiver measures the clock offset to the sender NTP-style over
`ping`/`pong`:

1. Receiver sends `ping` with `t = t1` (its clock).
2. Sender replies `pong` with the same `t` and `mt` (its clock).
3. Receiver, at arrival time `t2`, computes `rtt = t2 - t1` and
   `offset = mt - (t1 + t2) / 2`.

The official receiver keeps for the offset only samples with
`0 <= rtt < 2000` ms (it still reports round trips up to 60 s), keeps the
last 15, and uses the offset of the **minimum-RTT sample** (the
sample least distorted by queueing). The offset feeds two things: mapping
the video telemetry prefix (`cap`, `snd`) onto the receiver's clock for
end-to-end latency, and stamping `touch.t`/`pencil.t` in the sender's
clock. All of this is measurement plumbing: an implementation that skips it
loses latency numbers and input timestamps, nothing else.

### 8.2 Liveness (normative)

Each end treats prolonged silence as a dead link:

* The official sender reconnects after **more than 5 s** without any bytes
  from the receiver.
* The official receiver drops the connection after **more than 5 s**
  without any bytes from the sender (a static screen produces no video
  frames, so this matters).

Therefore each end MUST transmit *something* at least every ~5 s while the
connection is up. The `ping` messages exist for exactly this; both official
apps send theirs every **2 s**. An implementation MAY use different
timeouts but SHOULD keep the 2 s ping cadence so it stays comfortably
inside its peer's window.

Reconnection policy is the dialing sender's business, not the protocol's.
For the record, the official sender: redials ~1 s after a failure, gives
each dial attempt 5 s (a dial to a withdrawn Bonjour name hangs forever
otherwise), and gives a previously connected device a **10 s grace**
before declaring the session over. It ends sooner when the evidence is
unambiguous: after `closing`, after a few actively refused dials in a row
(reachable device, nothing listening), or when the receiver's Bonjour
service withdraws while the connection is down. `sleeping` also ends the
session, but the sender keeps waiting for the device to come back.

### 8.3 Video receipts (additive)

Optional, no `pv` bump. A sender that wants to know when its video reached
the receiver adds `"vr": 1` (receipt version) to its `ping`. From then on,
for that connection only, a receiver that supports receipts answers every
admitted video frame whose telemetry prefix carries `snd` with a control
message:

```json
{ "type": "vr", "s": 1765300000123 }
```

`s` is the frame's `snd`, echoed as an integer when the whole frame has
arrived (before decode). Receipts for frames of an earlier connection are
never sent, and none are sent before the session is admitted. A receiver
that ignores `vr` sends none; a sender that never asks sees none.

The official Mac uses receipts to keep video delay bounded where its own
send completions cannot see the queue (a tunnel or user-space network
stack that buffers megabytes): it holds new captures while the oldest
unreceipted frame is older than the recent minimum receipt delay plus a
priority-dependent slack (Latency 80 ms, Balanced 100 ms, Smoothness
200 ms), or while too many frames are unreceipted (8 / 16 / 30). A held
capture is replaced by the next one; and at least one frame goes out every
500 ms, so receipts resume as soon as the link does. Once receipts have
arrived on a connection, their absence never returns the sender to its
plain send-completion gate: an outage looks the same as silence, and that
gate would refill the hidden buffer with seconds of video. Only a new
connection starts without receipts again. Because the stream is ordered,
a receipt also covers every earlier frame.

A receiver that sends receipts says so in its `hello` (`"vr": 1`, additive). A
Mac that sees it sends a `ping` carrying `vr` as soon as the hello is accepted,
rather than with its first periodic ping about 2 s later, and holds captures
from the first frame. Until the first receipt it counts the base round trip as
zero. Without the field (older receivers) the Mac waits for the first receipt,
as before.

## 9. Session lifecycle

```mermaid
sequenceDiagram
    participant R as Receiver
    participant S as Sender
    Note over R: listen on pinned-mTLS media port, advertise (id, pv)
    Note over S: discover via Bonjour, or pick a USB device
    S->>R: TCP connect
    R->>S: hello (panel, scale, id, pv)
    Note over S: check id and current pin (every route)
    S->>R: welcome (pv, min) [pv 2+]
    S->>R: sessionInvite [pv 21+]
    R->>S: sessionInviteResponse (accepted) [pv 21+]
    Note over S: admitted: size and create the display, start capture
    alt hello.pv below welcome.min
        S->>R: updateRequired (target, store, message)
        Note over R: blocking update screen, ignore any video
    else compatible
        S->>R: video frames (IDR first: SPS + PPS + slices)
        S->>R: cursorImg, cursor (as the cursor changes)
        par every 2 s, both directions
            R->>S: ping (t)
            S->>R: pong (t, mt)
            S->>R: ping (sender health)
        end
        R->>S: touch / scroll / pencil / proximity
        R->>S: kf (when decode is lost)
        S->>R: IDR video frame
        R->>S: stats (every ~5 s)
        R->>S: hello with swapped dimensions (rotation)
        Note over S: rebuild display, stream restarts with new SPS/PPS + IDR
    end
    R->>S: sleeping or closing (best-effort)
    Note over R,S: connection closes
```

Rules already stated elsewhere, gathered:

* `hello` first, on every connection (6.1). Video starts only after it,
  and for a pv 21+ receiver only after `accepted` on that same connection
  (6.9).
* First frame after (re)connect is an IDR (5.3).
* Rotation is a re-`hello` on the live connection, not a reconnect (6.1).
* A new inbound connection replaces the current one, except another peer's
  while the session is admitted, which waits for its invitation to be
  accepted (section 1).
* Silence over ~5 s is death (8.2); `sleeping`/`closing` are best-effort
  courtesies, absence of them means nothing (6.1).

## 10. Versioning and evolution

Mechanics at a glance (the policy behind them lives in COMPATIBILITY.md):

* `pv` is a single integer, bumped **only when the wire changes**, never
  per release. Current: **22**.
* A peer that advertises no `pv` anywhere (TXT, `hello`, `welcome`) **is**
  protocol 1.
* Each side declares the oldest peer it supports (`welcome.min` on the
  wire; both official apps currently declare 1). `hello.pv < welcome.min`
  triggers `updateRequired`; `welcome.pv` below the receiver's own floor
  triggers a "update the sender" surface on the receiver.
* **Additive changes are free**: new optional fields and new message types
  need no bump, because unknown types and fields MUST be ignored (section
  6). Features that need both ends (like `pencil`) gate on the peer's `pv`
  and degrade below it.
* **Breaking changes are two-phase** (support both, saturate, then raise
  the floor and drop the old path). Never silent.

### State of the wire

| `pv` | Introduced |
|---|---|
| 1 | Baseline: framing, demux heuristic, video format, `hello`, `ping`/`pong`, `touch`, `scroll`, `kf`, `stats`, `cursor`, `cursorImg`, Bonjour TXT `id` |
| 2 | Version handshake: `pv` in `hello` and TXT, `welcome`, `updateRequired`, `sleeping`, `closing` |
| 3 | `pencil`, `proximity`; below pv 3 the receiver degrades stylus to `touch` |
| 3 (additive) | `hello.cursorPort` and the UDP cursor side channel (6.3); optional, no bump — later removed |
| 4 | `keyboard` (text/press/down/up); below pv 4 the receiver has no keyboard fallback and MUST NOT offer keyboard UI |
| 5 | `pointer` (absolute/relative movement, clicks, right button); below pv 5 the receiver uses legacy `touch` fallback |
| 6 | Receiver control-tray preference fields/messages; modifier down/up and modified atomic keyboard presses |
| 7 | Explicit `displayModeRequest` / authoritative `displayModeState` synchronization |
| 8 | Mac-authoritative `allowInputRequest` / `allowInputState` synchronization |
| 9 | Session-preserving `videoRequest` / `videoState`, including retained input-mapping geometry |
| 10 | Continuous `nativeAppGesture` magnify/rotate lifecycle (advertised; not yet injectable — see Appendix B) |
| 11 | Transcript-authenticated pairing and pinned mutual TLS 1.3 for LAN/AWDL media |
| 12 | Mac system audio: typed `0x01` media-frame marker (section 5A), AAC-LC config/packet frames, `audioRequest` / `audioState` |
| 13 | Mac-authoritative Mirror capture-source selection: `mirrorDisplayRequest` / `mirrorDisplayState` |
| 14 | Mac-authoritative Extend display shape: `extendShapeRequest` / `extendShapeState` (section 6.7) |
| 15 | Encoder-safe FPS ceiling and receiver-enforced maximum FPS: `maxFPSRequest` / `maxFPSState` (section 6.8) |
| 16 | Streaming priority: `streamingPriorityRequest` / `streamingPriorityState` |
| 17 | `mirrorUnavailable`: headless-Mirror offer to switch to Extend via the existing `displayModeRequest` |
| 18 | Session-scoped input consent: `allowInputState.state` |
| 19 | Optional HEVC video (section 5.4): `hello.codecs`, `streamCodecState`; codec capability comes from the field, never from `pv` |
| 20 | Smart Touch (Experimental): `smartTouchProbe` / `smartTouchProbeResult` |
| 21 | Session invitations: `sessionInvite` / `sessionInviteResponse` / `sessionInviteCancel` (section 6.9) |
| 22 | Optional QUIC transport (section 2.4): `_meowdisp-q._udp` hint, ALPN `meowdisplay-quic/1`, MEOW stream preface, `transports`/`qv` capability in `hello`/`welcome`; TCP unchanged, `min` stays 1 |
| 22 (additive) | Window workspaces (section 6.10): `hello.ws`, `welcome.features: ["window"]`, catalog/thumbnail/workspace messages, `displayModeRequest`/`displayModeState` `window`; gated by capability, no bump |
| 22 (additive) | Floating panes (section 6.10): `hello.ws` 2, `welcome.features: ["windowFloat"]`, `workspaceRequest`/`workspaceState` tile `layer: "float"` and `z`, saved-layout `schema` 4 `floats`; gated by capability, no bump, ws-1 receivers unchanged |
| 22 (additive) | Lifted floats (section 6.10): `welcome.features: ["floatLift"]`, float tile `lift: true` (left out of the picture and input while the receiver draws it); gated by capability, no bump |
| 22 (additive) | Overview pane (section 6.10): `welcome.features: ["overviewPane"]`, tile `overview: true` (every display in its arrangement, the Mac's camera in `zoom`); gated by capability, no bump |
| 22 (additive) | Text caret (section 6.11): `welcome.features: ["textCaret"]`, `keyboardState`, `textCaret`; gated by capability, no bump |
| 22 (additive) | Tailscale addresses (section 6.17): `welcome.features: ["remoteEndpoints"]`, `hello.remoteEndpoints`, `remoteEndpoints`; gated by capability, no bump |
| 22 (additive) | Exact key modifiers: `welcome.features: ["exactKeyModifiers"]`, `keyboard` `exactModifiers` on `press`/`down`/`up`; gated by capability, no bump |
| 23 | Trackpad `pointer` messages may carry `trackpadPoints: true` and `confined: true/false`. Relative motion then uses Quartz points. The sender honours confinement only with video on and a single display source, and applies its existing authorization to every event. Trackpad presses and scrolls follow the desktop cursor when confinement is off. Older peers retain the video-pixel path. |
| 23 (additive) | `welcome.features: ["trackpadLayout"]` allows a receiver to send `trackpadLayoutWatch` with `on: true` while video is off, renewing the five-second subscription as needed, or `on: false` to stop. The Mac sends `trackpadLayoutState` on changes at up to 30 Hz with at most 16 active desktop display records excluding mirrored copies (`id`, `x`, `y`, `w`, `h`, optional `name`) and an optional measured `cursor` (`x`, `y`). The records can include an active Extend display that remains reachable by the pointer. Positions are global Quartz points. The Mac checks admission, control and desktop privacy before sending, and uses no video capture for this data. |
| 23 (additive) | `welcome.features: ["scrollAtCursor"]` allows the receiver to send `scroll` with `scrollAtCursor: true`. Deltas are receiver points. The Mac scrolls at the actual cursor without moving it, including in Window mode. The normal input grant and privacy gates still apply. |
| 23 (additive) | An absolute hardware pointer press in Window mode may include normalized workspace `x` and `y` with the existing `pointer` `down`. The Mac verifies the target and sends the press once. Relative Trackpad presses still follow the actual cursor. Older peers ignore the additional fields and use the preceding move. |

---

## Appendix A: Minimal implementations

What a third-party client actually has to do, distilled. MUSTs from the
body of the spec apply; this is the checklist form.

**A minimal receiver** (turn a device into a display, no input):
listen on the pinned-mTLS media port (advertise via Bonjour if WiFi discovery is wanted), send
`hello` on connect, send `ping` every 2 s, deframe, apply the section 4
demux, feed video frames to an H.264 decoder honoring section 5 (skip the
telemetry prefix, watch for SPS/PPS changes), send `kf` when decode is
lost, ignore every control message it does not care about. `pong`
handling, stats, cursor rendering, and input are all optional layers on
top.

**A minimal sender**: discover or be told an address, dial the mTLS media port with a pinned identity, wait for
`hello`, reply `welcome`, encode H.264 per section 5 (4-byte start codes,
SPS/PPS on every IDR, one picture per frame), send an IDR on connect and on
`kf`, send `ping` every 2 s, ignore unknown control types. Input injection
(`touch`, `scroll`, `pencil`) and cursor forwarding are optional layers.

## Appendix B: Implementer's notes (non-normative)

How the official apps fill in the parts the spec deliberately leaves open,
recorded as hints for porters:

* **Sender, display:** macOS `CGVirtualDisplay` (private API) sized from
  `hello`, captured with ScreenCaptureKit, encoded with VideoToolbox in
  real-time mode, no B-frames, periodic keyframes off (IDRs only on demand).
  Linux equivalents that third parties have used: a headless Wayland
  output; on Windows, an indirect display driver.
* **Sender, input:** `CGEvent` for touch-as-mouse and scroll, tablet
  events for pencil. Semantic system gestures use macOS keyboard shortcuts
  posted as flagged key-down/key-up events; the sender does not synthesize a
  trackpad gesture or use private multitouch APIs. `keyboard.text` posts a
  paired key-down/up carrying the whole string as a Unicode string
  (`CGEventKeyboardSetUnicodeString`); `press`/`down`/`up` post ordinary
  virtual-key `CGEvent`s. The sender tracks which hardware keys are held so
  it can release them all on pause, disconnect, transport migration, or
  input being disabled — the same cancellation path touch and pencil use.
* **Receiver, decode/present:** VideoToolbox decode into
  `AVSampleBufferDisplayLayer` (or a Metal layer). Android ports use
  `MediaCodec` + `SurfaceView`.
* **Receiver, audio (section 5A):** `AVSampleBufferAudioRenderer` on its own
  `AVSampleBufferRenderSynchronizer` — deliberately not attached to the
  video layer, since the video path's "display immediately" low-latency
  behavior (no PTS scheduling, section 5.1) would conflict with a shared
  timebase. Each audio sample buffer is stamped with an absolute host-time
  PTS derived from `capturedAtMs` plus the ping/pong clock offset (section
  8.1), continuously calibrated against the most recent video frame's own
  presentation moment so audio lines up with when video for the same
  instant is actually appearing — recalibrated from audio's own timeline
  alone when no video is flowing (Video Off + Audio On). The receiver-local
  sync offset (product-level, never on the wire) adds delay on top of that
  target: a positive offset delays the audio buffer's PTS; a negative one
  instead holds the *video* frame's presentation call back by the same
  amount, computed from where video would have shown before any such delay
  — never both moving together, which would cancel the adjustment out.
* **Sender, audio capture/encode (section 5A):** ScreenCaptureKit
  `SCStreamConfiguration.capturesAudio` on the same `SCStream` as video
  (`excludesCurrentProcessAudio = true`, so a receiver's own future audio
  playback can't feed back in), encoded with `AVAudioConverter` to AAC-LC.
  Audio's on/off state is reconfigured on the live stream at runtime
  (`SCStream.updateConfiguration`) rather than tearing capture down, which
  is also what makes Video Off + Audio On possible: the stream survives,
  only its `.screen` output stops being encoded.
* **USB from non-Mac senders:** libimobiledevice's usbmuxd implementation;
  `iproxy` demonstrates the tunnel. For non-Apple *receivers*, defining an
  analogous binding (e.g. `adb reverse` of the mTLS media port) is enough; it must still terminate pinned mTLS.
* The sender logs receiver `stats` lines prefixed `PHONE-STATS`, so one
  log file tells the whole story when debugging a session.

## Appendix C: Document history

This file is versioned by git; the authoritative change log is
`git log -- PROTOCOL.md`. Substantive revisions:

| Date | Change |
|---|---|
| 2026-08-19 | Initial specification, written against `pv` 3 |
| 2026-08-26 | Additive: `hello.cursorPort` and the UDP cursor side channel (section 6.3) |
| 2026-09-14 | `pv` 4: `keyboard` message family (native keyboard input, M4) |
| 2026-09-14 | `pv` 5: `pointer` message family; `pv` 6: adaptive receiver controls and modifier shortcuts |
| 2026-09-14 | `pv` 7: receiver mode requests and Mac-authoritative Mirror/Extend state |
| 2026-09-15 | `pv` 11: transcript-authenticated pairing and pinned mutual TLS 1.3 for LAN/AWDL |
| 2026-09-16 | `pv` 12: Mac system audio — typed media-frame marker (section 5A), AAC-LC config/packet frames, `audioRequest` / `audioState` |
| 2026-09-17 | `pv` 13: Mac-authoritative Mirror capture-source selection (`mirrorDisplayRequest` / `mirrorDisplayState`) |
| 2026-09-18 | `pv` 14: Mac-authoritative Extend display shape (`extendShapeRequest` / `extendShapeState`, section 6.7); additive `hello.maxEncodeWide`/`maxEncodeHigh` now advertised by the official iOS receiver |
| 2026-09-18 | `pv` 15: encoder-safe FPS ceiling and receiver-enforced maximum FPS (`maxFPSRequest` / `maxFPSState`, section 6.8) |
| 2026-09-27 | `pv` 22: optional reliable-stream QUIC transport (section 2.4) with authenticated `transports`/`qv` capability |
| 2026-09-30 | Documented optional HEVC video (section 5.4, `pv` 19) and the `pv` 15/16/18 rows; no wire change. The sender now also falls back to H.264 when an HEVC encoder produces no frames or a new `hello` drops `"hevc"` |
| 2026-09-26 | Hardening, no `pv` change: session admission and input grants are per connection (section 6.9); the same `hello` identity/current-pin check on USB (section 2.2); the Remote Access knock declares its intent |
| 2026-10-25 | Additive, no `pv` change: `keyboard` `"down"` may carry `repeat`; the Mac Receiver sends the full physical-keyboard usage range |
| 2026-12-10 | Additive, no `pv` change: video receipts (`ping.vr`, `vr` message, section 8.3); the receiver reports round trips up to 60 s |
| 2026-10-27 | No wire change: Android receivers (section 2.2a); `hello.device` `"Android"` and `updateRequired.target` `"android"`. Cross-platform test vectors in `fixtures/receiver-protocol/` |
| 2026-10-27 | Additive, no `pv` change: opt-in same-Mac login-session TXT keys `hg`/`hn`/`sl`/`ss` on `_opendisplay-mac-pair._tcp` (section 2.1) |
| 2026-10-29 | Additive, no `pv` change: text caret (section 6.11), `welcome.features` `textCaret`, `keyboardState`, `textCaret` |
| 2026-10-29 | No wire change: Android supports the Remote Access knock (port 9003) and Pair over Remote (port 9004) over TCP (section 2.2a); shared endpoint and knock-frame vectors in `fixtures/remote/` |
| 2026-10-29 | Additive, no `pv` change: Remote Finder (section 6.12), `welcome.features` `files`, `filesRequest`, `files` |
| 2026-10-29 | Additive, no `pv` change: pane menus (section 6.13), `welcome.features` `menus`, `menuRequest`, `menu`, `menuPress`, `menuResult` |
| 2026-10-30 | Additive, no `pv` change: Close Window from Stage Peek (section 6.10), `welcome.features` `windowClose`, `windowClose`, `windowCloseResult`; Remote Finder writes and transfers (section 6.12); `windowCatalog` window `strip`, `windowThumbnail` `stale`/`reason` documented (section 6.10) |
| 2026-10-30 | Additive: Unified Clipboard (`clip`, `welcome.features` `"clipboard"`, section 6.15) |
| 2026-11-06 | Additive, no `pv` change: `keyboard` `exactModifiers` on `press`/`down`/`up`, `welcome.features` `exactKeyModifiers` |
| 2026-11-06 | Additive, no `pv` change: Fill Window on Mac / Restore Previous Size on Mac (section 6.10), `welcome.features` `windowFrame`, `windowFrame`, `windowFrameResult`, `workspaceState` tile `restore` |
| 2026-11-15 | Additive, no `pv` change: hidden `cursor` reports may carry `x`, `y` outside 0..1 with `"why":"display"` and optional `rx`, `ry`; Window mode `"why":"pane"` with `px`, `py`, `pw`, `ph` (section 6.2, `cursor`) |
| 2026-11-15 | Additive, no `pv` change: optional `desktopSize` (`"standard"` / `"larger"` / `"largest"`) on `extendShapeRequest` / `extendShapeState` (section 6.7); presence in the state means supported, older peers ignore it |
| 2026-11-15 | Additive, no `pv` change: display arrangement editing (section 6.10), `welcome.features` `displayArrange`, `displayArrangeRequest`, `displayArrangeState`, `displayArrangeKeep`, `displayArrangeRevert` |
| 2026-11-15 | Additive, no `pv` change: display actions under `welcome.features` `displayArrange`: `displayIdentify`, `cursorToDisplay`; `windowCatalog` resent on display changes while browsing (section 6.10) |
| 2026-11-15 | Additive, no `pv` change: overview cursor under `welcome.features` `displayArrange`: `overviewCursorWatch`, `overviewCursor` (section 6.10) |
### 6.16 Lock This Mac (`lockMac` / `lockMacResult`)

Offered when the Mac's `welcome.features` lists `lockMac`; works in every display mode.

- Receiver → Mac: `{"type":"lockMac","req":N}`.
- Mac → receiver: `{"type":"lockMacResult","req":N,"result":R}` with R one of
  `locked` (macOS shows its lock screen), `control` (this device doesn't have control),
  `accessibility` (MeowDisplay may not post keys on this Mac) or `failed` (the Lock Screen
  shortcut was posted but macOS didn't lock within 3 s).

Needs control (the same grant as remote input) and an admitted session. The Mac posts its own
Lock Screen shortcut (Control-Command-Q) with public API and reads the session's lock state to
answer; it never reports `locked` without seeing it. Unlocking needs the Mac's login password.
Receivers ask before sending and show the answer; with no answer in 8 s they show it as failed.
The Mac also locks its screen before quitting while the Privacy Shield covers it (not when
macOS is logging out, restarting or shutting down).

### 6.17 Tailscale addresses (`remoteEndpoints`)

Optional and additive: no `pv` bump. Lets a paired Mac and device reach each other over
Tailscale without anyone typing an address.

* **Capability.** The Mac lists `"remoteEndpoints"` in `welcome.features`; a receiver sends
  `hello.remoteEndpoints: 1`. A side sends the message only when the other side declared it.
* **Message**, either direction, only on an admitted session (never in demo sessions):
  `{"type":"remoteEndpoints","names":["mac.tail1234.ts.net"],"ips":["100.101.102.103","fd7a:115c:a1e0::1"]}`.
  Each side reports only its own addresses. There is no port and no peer field: the session's
  authenticated peer is the subject, and ports are the protocol's own (9001 media, 9003 knock).
  Empty or missing lists mean "nothing to report" (no Tailscale, or the person turned automatic
  Remote Access off), and the other side forgets what it learned from this peer.
  Optional `"node":[...]` (additive) names which of `ips` belong to the sender's built-in
  Tailscale node; the rest are its Tailscale app's. Same list rules as `ips`; an entry that is
  not also in `ips` is ignored. A side reports again, on the same connection, when its addresses
  change (for example its built-in node started), still at most once per 10 s.
* **Limits.** A frame over 1024 bytes, a list that isn't an array of strings, more than 8 values
  in a list, or a value over 253 bytes drops the whole message. A side sends at most one report
  per 10 s and ignores reports closer together.
* **Acceptance** (`TailnetEndpointFilter`, shared vectors in `fixtures/remote/`): IPv4 in
  100.64.0.0/10 except 100.100.100.100, IPv6 in fd7a:115c:a1e0::/48, MagicDNS names
  `<host>.<tailnet>.ts.net`. Names are lowercased, IPv6 written in RFC 5952 form, duplicates
  dropped, at most 2 names and 4 addresses kept.
* **Storage.** Kept per paired peer, apart from any typed address, which a report never replaces
  or changes. An entry is bound to the peer's pin (SHA-256 of its SPKI) and expires 30 days after
  its last refresh; Forget removes it.
* **Trust.** An address is only a routing hint. Every connection to it is the usual pinned mutual
  TLS; a report never creates, changes or approves a pairing.

### 6.18 Mac lock state (`macLockState`)

Optional and additive: no `pv` bump. The Mac lists `"macLockState"` in `welcome.features`.

- Mac → receiver: `{"type":"macLockState","state":S,"remoteUnlock":B}` (plus `lockScreen`, 6.19) with S one of
  `unlocked`, `locked` (macOS shows its lock screen), `switchedOut` (Fast User Switching: another
  login session is on the console) or `unknown` (the session couldn't be read). Every value other
  than `unlocked`, including one a receiver doesn't recognise, means locked.
- Sent on every change, and right after `welcome` when a receiver connects while the Mac is
  already locked. On a change to a locked state it is followed by `inputReset` and
  `videoState` with `enabled:false`, so a receiver that doesn't know `macLockState` still drops
  its last picture.
- While locked the Mac sends no media (video, audio, window frames), no cursor or cursor image
  (except to a device showing the lock screen, 6.19) and
  none of `windowCatalog`, `windowThumbnail`, `appIcon`, `workspaceState`, `workspaceView`,
  `workspaceBackdrop`, `appCatalog`, `displayThumbnail`, `files`, `menu`, `menuResult`,
  `appLaunchResult`, `windowCloseResult`, `clip` or `textCaret`. Session messages (`welcome`,
  pings, `videoState`, `allowInputState`, `inputReset`, `lockMacResult`, mode and profile states)
  still go, so nothing reconnects. Window captures and listings stop and restart on unlock; the
  first frame after it is a keyframe.
- Input received while locked is dropped, whatever the grant. `allowInputRequest` while locked: a
  device set to Ask is refused (`notAllowed`) without a prompt, Never Allow is refused as before,
  Always Allow is granted but input still waits for the unlock. `lockMac` while locked answers
  `locked`.
- `remoteUnlock` is `true` only when this device may show the Mac's own lock screen (6.19), now
  or after the step `lockScreen` names; older Macs always send `false`. No message carries a
  password. Receivers show an opaque locked screen, forget stills, window names and anything in
  progress (drags, Stage Peek, pickers), keep the layout, and ask for the window list again after
  the unlock.

### 6.18.1 Display sleep (`macDisplaySleep`)

Mac -> receiver: `{"type":"macDisplaySleep","asleep":Bool}`. Sent to the admitted receiver when
the Mac's displays go to sleep or wake, and once on every admission, first or re-admission, as a
snapshot of where they stand (a new session can start while they already sleep, and sleep usually
drops the transport, so the connection that heard the change is gone). The snapshot reports and
never wakes. Additive: a receiver that doesn't
know it ignores it, and a receiver that never hears it assumes the displays are awake.

A session can outlive display sleep: the transport stays up or reconnects in a dark wake, but
there is nothing to capture. On `asleep: true` a receiver drops its last picture and shows that
the Mac is asleep, with one explicit action that sends `promoteInteractiveWake` (the request Wake
& Connect sends). The Mac never wakes itself for a connected viewer. On `asleep: false` capture
resumes through the existing wake paths, and `macLockState` decides what may be shown.

Only an explicit request wakes the Mac. The Mac decides this per admitted connection, from the
`intent` of that connection's own `sessionInvite` (6.9, `manual` only for a Connect or Wake &
Connect the user asked for, on the receiver or on the Mac), never from a label or from discovery
metadata, and only once the connection is authenticated and admitted. A start that finds no
display (Mirror or Window) wakes the displays once for a `manual` session. An `automatic` one
(auto-connect, a redial, an unsolicited Mac-side dial, any re-admission after the first) never
does: it stays admitted and authenticated, the Mac reports `asleep: true`, and the start keeps
waiting while the displays sleep, so it neither fails nor offers Extend. It captures when macOS
wakes by itself or when the user sends `promoteInteractiveWake`, which keeps working unchanged
for either kind of session. A manual intent never carries over to a later connection or
invitation. Authentication, pairing and input consent are not affected.

### 6.19 Lock screen control (`lockScreenRequest`, `macLockState.lockScreen`)

Optional and additive: no `pv` bump. The Mac lists `"lockScreenControl"` in `welcome.features`.
Who may use it, and what the Mac enforces: SECURITY.md "Lock screen control".

- While not `unlocked`, `macLockState` also carries `"lockScreen":L`:
  - `available`: the device may ask to show the lock screen now.
  - `active`: it is shown on this device.
  - `needsControl`: ask for control first (`allowInputRequest`); the Mac grants it without a
    prompt (Always Allow), then answers `available`.
  - `needsFullDesktop`: switch to Full Desktop first (Window view and Extend can't show it: the
    login window is only on the main display); receivers pick Mirror, the main display, where
    macOS shows its login window. Control is asked for again on the new connection.
  - any other word: not offered; the word is the Mac's reason (`controlBeforeLock`, `turnedOff`,
    `neverAllow`, `inputOff`, `otherUser`, `notAdmitted`, `windowView` (also sent in Extend),
    `unavailable`). `turnedOff`: the Mac's owner turned Allow Lock Screen Control off for this
    device (it otherwise follows the input policy: on with Always Allow, SECURITY.md). Unknown
    words mean not offered. `unavailable` right after connecting can mean the Mac hasn't matched
    the connection to its device settings yet; a receiver that just switched modes for this waits
    for the next `macLockState` (or its own timeout).
  `remoteUnlock` is `true` for the first four. A receiver treats `remoteUnlock:false` as not
  offered whatever `lockScreen` says.
- Receiver → Mac: `{"type":"lockScreenRequest","show":true|false}`. The Mac answers with
  `macLockState`. `show:true` when allowed: `lockScreen:"active"`, then `videoState` with
  `enabled:true` and fresh frames of the lock screen (a keyframe first; nothing from before the
  request), and `cursor`/`cursorImg` again, for this device only, while it lasts. With `active`
  the Mac sends `"lockScreenView":V`: this view's number, a positive integer it never reuses (any
  connection, any device). Macs before it send none. `show:false`: the view ends, `lockScreen:"available"`, `videoState enabled:false`.
- While `active`, the Mac accepts only `touch`, pointer `move`/`moveRelative`, `down`/`up` with the
  left button, and `keyboard` `press`/`down`/`up` of character keys, Space, Return and Delete
  (not Tab, the arrows, Escape or Forward Delete) with only `shift`, `option` or `capsLock` in `modifiers`,
  `modifierDown`/`modifierUp` of Shift or Option, and `text` of up to 128 printable characters.
  Everything else is dropped. Releases always go through.
- The Mac ends the view (`lockScreen` no longer `active`, `inputReset`, `videoState
  enabled:false`) when it is no longer allowed (checked on every input event too), after 120 s
  without input, or on unlock. On unlock `macLockState` says `unlocked`, `inputReset` follows, and
  the session continues as before; a receiver that switched modes to show the lock screen switches
  back (also when the attempt failed or was refused after the switch).
- Lock episodes. While a receiver sees the Mac locked (any `macLockState` but `unlocked`, until it
  hears `unlocked` or the connection ends) it adds `"lockScreen":true` to every input message it
  sends: `touch`, `pointer`, `keyboard` (`cancel` too), `scroll`, `pencil`, `proximity`,
  `gesture`, `nativeAppGesture`, `smartTouchProbe`, `windowAction`, `workspaceFocus`,
  `menuPress`, `appLaunch`, `windowClose`; while it shows view V (it asked on this connection and
  the Mac said `active` with V) also `"lockScreenView":V`. Whenever its tag changes it first ends
  everything in progress (touches, drags, scroll momentum, Pencil strokes, gestures, held keys,
  with the old tag) and sends `keyboard` `cancel`. Older receivers send no tag; nothing changes
  for them. The Mac:
  - delivers tagged input only to the live view V names on this connection (any other number, a
    bare `true`, a boolean, string or non-positive V: not delivered), and untagged input only when
    no view is live on this connection (while locked otherwise, the privacy gate drops it as
    before). Tagged input arriving after the view ended (an unlock in between, a hide, a new view,
    a reconnect, a revoke) never reaches the desktop or another view. Untagged input otherwise is
    ordinary input (no hold after an unlock).
  - on a live view takes only what the login window needs (above): `scroll`, `pencil`,
    `proximity`, `gesture`, `nativeAppGesture`, `smartTouchProbe` (answered `false`), `windowAction`,
    `workspaceFocus`, `menuPress`, `appLaunch` and `windowClose` never act while a view is live and
    never act tagged, ends and cancels included (nothing of theirs was pressed).
  - Keystrokes (`keyboard` `press`/`down`, one each; `text`, one per character) and presses
    (`touch` `began`, `pointer` `down`, one click each) that are refused are reported to that
    receiver: `{"type":"lockScreenInputRefused","count":N,"clicks":C,"reason":R}`, R `unlocked`
    (tagged, the Mac is unlocked now), `notShown` (tagged for no view live on this connection) or
    `untagged`. Receivers say so in one line ("1 click wasn't sent: the Mac unlocked").
  - Moves (`touch` `moved`, `pointer` `move`/`moveRelative`, an unknown action) and the other
    families that can't go are dropped without a report.
  - Releases (`keyboard` `up`/`modifierUp`/`cancel`, `touch` `ended`/`cancelled`, `pointer` `up`)
    always go, and release only what their own episode (the desktop, or that view) pressed: held
    keys, modifiers and buttons are released when a view starts or ends and before anything of
    another episode acts, so nothing is left held, nothing crosses an unlock, and a release from
    another episode releases nothing.
- An Ask device in Window view or Extend whose control a person granted on that connection before
  the lock is offered `needsFullDesktop`: when it asks to switch to Mirror the Mac keeps a
  one-time, Mac-internal ticket (never on the wire) bound to the device's pinned key, this lock
  and this login session on the console, valid 10 s; the new Mirror connection is told
  `needsControl` and its first `allowInputRequest` is granted once without a prompt. Without such
  a grant it is told `controlBeforeLock`; nothing is asked or granted behind the lock.
- The view belongs to the connection that asked: any new connection starts without it and must
  send `show:true` again. A receiver never treats `active` it didn't ask for on the current
  connection as shown (it answers `show:false`). `show:true` starts a view at most once per 5 s
  per connection; a quicker one is answered with the current `macLockState`.

#### 6.10 addendum: Windows closed on the Mac (`workspaceRequest` `watch`, `workspaceState` `gone`)

Additive: a Mac that doesn't know `watch` ignores it and never sends `gone`; a receiver that
doesn't know `gone` ignores it.

- Receiver → Mac, in `workspaceRequest`: `"watch":[{"window":N,"gen":G},…]`, every window the
  receiver holds on this Mac (shown panes, other tabs, floating panes, tucked or not) that it saw
  listed on this connection, at most 128. Whole displays and panes that follow an app aren't
  sent.
- Mac → receiver, in `workspaceState`: `"gone":[{"window":N,"gen":G},…]`, the watched (or shown)
  windows proved closed. Proof comes from the window server's list of every window (any Space,
  minimized, hidden, any layer): the id missing from two reads at least 1 s apart, or the id now
  owned by another process than the one it was listed under. Not being in `windowCatalog`
  (minimized untitled windows, Stage Manager's strip, Mission Control, other Spaces, a skipped
  listing, capture loss) is never proof, and a read that returns no windows concludes nothing.
  A proved window stays in `gone` while it is watched.
- The receiver acts only on a `gone` entry whose `gen` is the one it holds for that window: a
  floating pane holding it is removed (tucked too), a tab is removed and its pane shows the next
  tab, and a pane whose last window closed stays in place, empty, with Choose Window and Remove
  Pane (saved as `emptied` in the layout record until the person fills or removes it). This isn't
  an undoable edit, and undo never brings a closed window back. A window that closed while
  disconnected isn't removed (it shows as unavailable, as before).

#### 6.10 addendum: Auto-Pan (`workspaceRequest` `autoPan`, `pointer` `autoPan`, `workspaceState` `asked`)

Additive: a Mac that doesn't know `autoPan` ignores it (on the request and on pointer moves); a
receiver that doesn't know `asked` ignores it.

- Receiver → Mac, in `workspaceRequest`: `"autoPan":{"panes":B,"overview":B,"floats":B}`, which
  Window-mode views follow this receiver's relative pointer near their edges:
  a `pointer` `moveRelative` with `trackpadPoints`, or with `"autoPan":true` (any relative move
  this receiver makes in Window mode — Trackpad mode, Direct Touch's precision move — over a
  window or Full Desktop pane or a float, whose moves go in canvas pixels without `trackpadPoints`).
  Views that may follow:
  window and Full Desktop panes, the Overview pane, floating panes. A missing key inside the
  object is false. A request without `autoPan` (older receivers) keeps the earlier behaviour: the
  Overview pane follows, nothing else does.
- Following uses the Overview pane's rule (`EdgeAutoPan`): within 12% of the pane's shorter side
  of its edge, the view moves just enough to keep the pointer there, never past the picture's
  edges, never zooming; a view panned past an edge by hand stays unless following brings it back.
  The pointer then moves over the pane's whole picture, not only what shows. Absolute input
  (touches, a pointer over the picture) and relative moves with neither `trackpadPoints` nor
  `autoPan` (older receivers) never move a window or display pane's view on the Mac. The pointer
  `autoPan` flag alone moves nothing: which views follow is the request's.
- Absolute input needs nothing new on the wire. A receiver may scroll a zoomed or filled pane while
  a finger or mouse pointer is held at its edge (`EdgeAutoScroll`): it changes the pane's `zoom`
  centre through ordinary `workspaceRequest`s, exactly as a two-finger pan does, and moves the
  pointer back under the finger with ordinary absolute `pointer` moves. (Receivers since 2.2,
  2026-11: Round 9; before that only Trackpad mode's moves carried `autoPan`.)
- Mac → receiver, in `workspaceState`, for a window or display pane (or float) whose view
  followed and a frame drawing it went out: `zoom` is that drawn view, `"asked":[scale,cx,cy]` the
  requested zoom it moved from and `view` the request's view epoch it answers (until such a frame,
  the state reports the asked view with no `asked`). The Mac keeps the followed view while the
  receiver keeps asking for that zoom, rotation and fit for the same pane (a move or resize keeps
  it); any other request, or a new pane generation, drops it. The receiver starts its next pinch or
  pan, and draws a float it holds, from `zoom` while `view` is the epoch it last sent for that pane
  and `asked`, `rotation` and `fit` match what it asks for.

#### 6.10 addendum: Add to Current Stage (`windowAction` `addToStage`)

`{"type":"windowAction","action":"addToStage","window":ID,"gen":G}` (needs control, Window mode):
the Mac finds the one item in Stage Manager's side strip whose `AXWindowsIDs` holds that window
and performs that item's own `AXAddToStage` accessibility action (never a click by position),
then checks the window left the strip within 2 s. The whole strip item joins the stage. The
answer rides in `workspaceState` for 8 s: `"stageAdd":{"window":ID,"result":R}`, R one of
`added`, `notInStrip`, `ambiguous`, `accessibility`, `failed`. A pane whose window was added
gets a fresh stream through the usual back-from-the-strip recovery (no reconnect).
The Mac offers it only with `"stageAddAvailable":true` in `workspaceState`; receivers hide it
otherwise. macOS 27 acknowledges AXAddToStage without the window joining the stage, so the Mac
currently never sends it (research: RESEARCH-2026-10-30-add-to-stage.md in the integration folder).

#### 6.10 addendum: Mission Control (`workspaceState` `missionControl`, `windowAction` `missionControl`)

While Mission Control is open on the Mac, macOS pauses every window capture. In Window mode the
Mac then adds `"missionControl":"open"` to `workspaceState` and holds paused panes as `paused`
without restarting them (no reconnect loop); without the field it is closed. Display sources
(Full Desktop in a pane) keep streaming: the display shows Mission Control itself. Receivers say
so only on the Window-view panes and floats it holds (a window source that is `paused`, `waiting`
or `retrying` while the field is present; never a display): "Paused while Mission Control is open",
with one button: Exit Mission Control with control, Request Control to Exit without it (then
Exit), Awaiting Approval while asked, or, when the Mac takes no control requests from this device,
the text "Press Esc on the Mac to close it." Its × folds it on that device to a small "Paused ·
Mission Control" status that brings it back; nothing is sent. The pane's menu and its
accessibility action offer the same way out. Folds are forgotten when Mission Control closes.
(Before 2026-11: one banner over all of Window view, covering a Full Desktop pane that was fine,
and before that one pane's inline button, which floats could hide.) When it closes, macOS resumes
the captures; a pane still paused after the usual 2 s gets one fresh stream.

`{"type":"windowAction","action":"missionControl","exit":true}` (needs control): the Mac checks
that Mission Control is open right now and only then posts Escape; otherwise nothing is sent.

Detection (macOS 27, no public API says so): a window owned by WindowManager or the Dock covering
a whole display (CGWindowList) gates an Accessibility check for WindowManager's `mc.display`
group or the Dock's `mc` group. Polled twice a second only while a Window-mode session is live.
Older Macs never send the field; older receivers ignore it and see paused panes as before.

### 6.20 Adaptive Automatic and "Use less data" (#123)

Optional and additive: no `pv` bump, no welcome feature, no new message type. Every key below
rides on a message that already exists. A peer that does not know a key ignores it; absence means
today's behaviour. Garbage or out-of-range values read as absent: every number is range-checked as
a double before the Mac converts it, so `1e300`, `-1e300`, NaN, infinities, a string, a bool or an
object in a number's place is simply absent, never a crash. The hello's existing `scale` is used for
the readability floor only inside 0.5…8. Numbers are JSON numbers; a JSON bool is never accepted
where a number is expected (and the reverse). Thresholds and the real-world
effect are untuned and PENDING HARDWARE (docs/performance/adaptive-streaming.md).

**Receiver `hello`** (re-sent when a value the Mac uses changes: `effHz`, `adaptiveTelemetry`, the
`cost` class or confidence, `saveData` or `saveDataAnswer`. A change of the `iface` kind alone does
not re-send. The official receivers check on their ~2 s ping tick and re-send at most once per 5 s
since the last hello, carrying the latest values, so a flapping value cannot cause a hello storm.
A hello sent for another reason carries the current values and resets that interval):

- `effHz` (int 1…240): the screen's current effective refresh. iOS: the screen's
  `maximumFramesPerSecond`, at most 60 while Low Power Mode is on. Mac Receiver: the main
  `NSScreen.maximumFramesPerSecond`. Absent: the Mac negotiates FPS exactly as before
  (`maxFPS` only).
- `adaptiveTelemetry` (int, `1`; a later version up to 10000 also counts): the receiver adds the telemetry keys below to `stats` while the
  Mac announces adaptive mode. Only honoured together with a valid `effHz`; the official receivers
  always send both or neither. Absent: the Mac keeps its fixed Automatic policy for this receiver.
- `cost` (object): a cost hint for the receiver's own media connection path,
  `{"cost":C,"conf":F,"iface":I}`. C is `unmetered`, `expensive`, `constrained` (Low Data Mode) or
  `unknown`; F is `low`, `medium` or `high` (high = the connection's own path); I is `wifi`,
  `wired`, `cellular`, `tunnel` or `unknown`. A tunnel (Tailscale) is never reported as cellular;
  through a tunnel "not expensive" is `unknown`. Class and flags only: never an SSID, address,
  interface name or carrier. Missing or invalid `cost`/`conf`: the hint is ignored; an invalid
  `iface` reads as `unknown`.
- `saveData` (`"off"`, `"on"` or `"auto"`): the receiver's "Use less data" setting. iOS and the Mac
  Receiver send it (Automatic until the user picks another value). Absent (a build that predates the
  setting, Android) = today's behaviour (never data-saving).
- `saveDataAnswer` (`"saveData"` or `"keepQuality"`): the remembered answer to the one-time
  suggestion, or the explicit full-quality choice in Settings. Absent: not answered. Only iOS sends
  it: the Mac Receiver has no mobile-data suggestion, so in Automatic it saves data only on clear Low
  Data Mode (at either end).

**Mac `ping`**: `"adaptive":1` while the Mac runs the adaptive controller for this session (the
Mac's Adaptive Automatic (Beta) switch is on and its Streaming Mode is Automatic). Any other value
or absence means not announced. A receiver that sees it sends `stats` every ~2 s instead of every
~5 s and adds the keys below; a ping without it, or no ping for 6 s, returns to the old cadence and
the old `stats` content.

**Receiver `stats`** while announced (window = the time since the previous `stats`):

| Key | Meaning |
| --- | --- |
| `win` | window length in seconds (0.5…30); required for the others to be read |
| `deliveredFps` | frames that reached the presentation hand-off, per second |
| `decodedFps`, `enqFps` | decoded / enqueued frames per second (defined; the official receivers do not send them yet) |
| `dec95` | decode time p95 in ms (Metal path only) |
| `presAge`, `late` | presenter queue age (ms) and late drops (defined; not sent yet) |
| `jit` | mean change between consecutive control round trips in the window, ms (`rtt` is the existing key) |

`rtt` keeps its meaning and its whole-millisecond rounding: the last control round trip, so 0 means
under 0.5 ms (Thunderbolt, the same Mac) or no `pong` yet. The Mac's controller treats one 0 as
unknown and three 0 samples in a row as a 0 ms baseline, so a sub-millisecond link can still show
network headroom.
| `thermal` | 0 nominal, 1 fair, 2 serious, 3 critical |
| `lowPower` | bool, Low Power Mode |

**What the Mac does with them.** Custom mode: exactly today's behaviour. With the Beta switch off,
old receivers (no keys) get exactly today's behaviour. With the Beta switch on, a receiver that
sends `effHz` + `adaptiveTelemetry` gets a per-receiver controller: FPS changes take the live
capture update (which also recreates the encoder at the new rate), bitrate changes recreate the
encoder session (with a keyframe), and raster changes restart that receiver's capture. Rate limits,
per receiver and whatever caused the change (the controller, a data-policy change, a thermal or
policy clamp, a reset on reconnect, or a receiver switching between sending the telemetry keys and
not): at most one raster raise per 20 s after the previous adaptive capture restart (counted from
when that restart really ran), and at most one bitrate change per 4 s. The controller's own lower
raster (a severe step down or a failed probe's revert) is not held. A change inside its limit waits
and the latest wanted point applies when the limit has passed; the parts of a change that are not
limited (FPS, and bitrate outside its own limit) apply at once. After 30 s without receiver `stats`
telemetry, the receiver gets today's fixed point again, through the same limits, until telemetry
resumes. A raster step whose captured size equals the current one
(the receiver's decode ceiling, `maxEncodeWide/High`) is not a restart. The bitrate never goes above
the Best target (18 Mbps). **Source cap (switch on only):** the Mac never captures above the
source's own refresh in Mirror (the mirrored display's refresh) and Extend (the virtual display's),
for every receiver, old receivers without the keys included (they otherwise keep today's fixed
point). A reading below 24 Hz counts as unknown (no cap). Window view has no source cap.

**Leaving data saving (Automatic only, per receiver).** A data-policy change toward saving (from
`saveData`, `cost`, `saveDataAnswer` or the Mac's own Low Data Mode, described next) applies at once.
A change back to full quality applies only once saving has been in effect for 20 s, and then as one
step: if it restarts capture, it also waits for the 20 s restart limit (at most one more 20 s), so
its FPS and bitrate normally do not return ahead of its raster (after 40 s the return no longer
waits, and a raster still inside the restart limit follows later). Until then the Mac keeps saving and keeps the
latest request; a request to save again cancels it, and the last request always wins. Saving set
before the first capture starts is left at once. A receiver that flips the preference or its cost
hint on every hello therefore costs at most one capture restart and about three capture or encoder
updates in all per 20 s, not one update per hello. With the Adaptive Automatic switch on and a
receiver that sends telemetry, turning saving on can lower a raster the controller raised a moment
before, so there the bound is two capture restarts per 20 s. Old receivers (no `saveData`) and Custom are not
affected.

"Use less data" works with the switch off too: in Automatic, the Mac uses a conservative point
(Balanced raster and bitrate, at most 60 FPS) for that receiver when `saveData` is `on`, or `auto`
with clear Low Data Mode evidence, or `auto` with clear metered evidence and
`saveDataAnswer:"saveData"`. Evidence from both ends counts, with one limit on the Mac's side: Low
Data Mode set on the Mac (its media connection's `isConstrained`) counts like the receiver's own;
a metered Mac path (`isExpensive`) alone never changes quality. The Mac reads its own path before
the first capture is configured whenever the path is already known. `saveData:"off"` is full
quality always, Low Data Mode included (a deliberate, reversible override). `keepQuality` (the "No"
answer, or Full Quality under On Mobile Data) only means "don't save on mobile data": with
`saveData:"auto"`, Low Data Mode at either end still saves. A capture restart caused by a data-policy
change (not by the controller) happens at most once per 20 s per receiver; a raster that changes
again inside that time waits, and the latest one applies when the 20 s have passed, so a flapping
path or hint cannot restart capture repeatedly. A change that needs no restart (FPS, bitrate)
applies at once. Saving data never stops or refuses a stream. Android sends none of these keys yet
(parity gap).
