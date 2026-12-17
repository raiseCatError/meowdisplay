# Experimental streaming settings (Mac)

Settings > Streaming > Experimental in the Mac app holds sender behaviours
that measured well on some connections but are not yet standard.

- Every experiment is off by default. Off means exactly the standard
  behaviour.
- Each one is stored on the Mac (`UserDefaults`) and kept across launches.
- **Restore Standard Behavior** turns every experiment off and removes what
  was stored.
- A change reaches running streams at once, with no restart
  (`MacSender.applyExperimentalStreaming`).
- Each experiment checks where it may run (mode, encoder, data saving, route)
  in the sender. A stored "on" never forces it onto a stream it does not suit.
- These are Mac sender behaviours. Receivers need no update. They see
  ordinary video, and at most a message every shipped receiver ignores.

Code: `Mac/ExperimentalStreamingSettings.swift` (the stored set),
`Mac/StreamingSettingsView.swift` (the section), `MacSender` (where each one
runs). Tests: `ExperimentalStreamingSettingsTests`,
`ExperimentalStreamingSenderTests`, and one test class per experiment.

## Sharpen Still Screens

When the screen stops changing, the Mac encodes the last captured frame again,
so the encoder can spend bits on what is still soft. ScreenCaptureKit sends no
frame while nothing changes, so without this the receiver keeps the last frame
it decoded, which is often the softest one (the keyframe after a connect, the
end of a scroll).

- Schedule (`StillScreenRefinement`): 600 ms after the last captured frame,
  2 re-encodes one frame interval apart. A new frame ends the refinement and
  starts a new wait. Turning it on while the screen is still refines the frame
  already shown. A pause or capture restart drops a pending refinement.
- Runs only for Mirror and Extend (not Window view), on a hardware encoder,
  while capture is running and the session could send a live frame
  (connected, admitted, video on), at an encoder target of 8 Mbit/s or more,
  and not while the stream saves data. A backed-up pipeline (pending encodes,
  pending sends or overdue delivery) defers a re-encode without spending it.
  Overdue delivery defers it even when the delivery window would let a probe
  frame through: the probe is kept for the next live frame.
- Repeats follow the current frame rate, read again at each repeat.
- Stream Diagnostics counts the re-encodes as `sender.submit.still_refinement`.

Evidence (`tools/research/encoder-quality` streamlab rounds 2 and 3, HEVC,
2560x1600 and 1920x1200, M2):

- Quality: about +3 dB text-edge PSNR on still text after typing, within
  0.2 dB of refining 8 times after 150 ms, with 4-8 times fewer re-encodes.
  At most 2 re-encodes per still period: up to about 60 KB at 2560x1600.
- Delay to new content: a re-encode holds the sender queue for one encode
  (about 12 ms at 2560x1600) and cannot be preempted, so a new frame that
  arrives during one waits that long. The bound is "rarely, and by at most
  one encode", not "never". Across 32 cases (typing every 180, 400 and 700 ms,
  bursts; Latency and Balanced priority) the first frame after stillness
  stayed within 2 ms of its p95 without refinement, one case +4 ms. Refining
  8 times after 150 ms added 7-8 ms p95; submitting re-encodes from their own
  thread added 18 ms p95 and is not used.
- Slow links: at 4 Mbit/s the re-encode bytes delayed the next burst (p95
  24.6 ms to 42-46 ms), and pausing while sends were pending did not fix it
  reliably. Hence the 8 Mbit/s floor.
- Refinements do not pass through the frame-rate limiter, so the next live
  frame is never held for them. Re-encodes use the host clock as their
  presentation time, as the drop and reconnect replays do: the gap since the
  last frame is what gives a re-encode its bit budget. A live frame captured
  just before a re-encode but delivered after it goes to the encoder 1 ms
  after the re-encode, so timestamps keep increasing
  (`StillRefinementTimestampFloor`). Diagnostics keep its capture time.

## Keep Remote Connections Ready

On a Built-In Tailscale connection, while nothing else is being sent, the Mac
sends a tiny message often enough that the next change goes out at full speed.

The integrated Tailscale node runs its own TCP stack. Like any TCP that
follows RFC 5681, it shrinks the send window back to its start when the
connection has sent nothing for longer than the retransmission timeout. A
still screen sends nothing, so on a slow path the first frame after a pause
goes out through a small window again: after 12 s idle on a 300 ms DERP relay
path it arrived 1.6 s late (R-026).

- Message: `{"type":"pong"}`, a `pong` without `t` or `mt`. Every shipped
  receiver (iOS and Mac 2.0 to 2.2.1, Android 2.0) drops it before reading
  anything else, so it needs no protocol change (PROTOCOL.md 6.2). The sender
  writes it straight to the control channel, so it does not count as the
  connection's own traffic.
- Interval (`RemoteKeepWarm`): 0.8 x the retransmission timeout, estimated as
  RFC 6298 does (smoothed round trip + 4 x its variation, at least 200 ms)
  from the receiver's video receipts, kept between 100 ms and 1 s. Any other
  write (a frame, sound, a ping) moves the next message back.
- Runs only when the dial went through the integrated Tailscale node, and only
  once a receipt round trip is known (receivers from 2.3). Never on the local
  network or USB, and not below a 20 ms smoothed round trip, where it gains
  nothing.
- Runs for as long as the screen stays still, until the stream resumes or
  the session ends. There is no time limit (see the 45 s results below). A
  new connection learns its round trip again.

Evidence (`perf-research/idleexp`, gVisor TCP, shaped link, 3 runs each),
first frame after a still spell (12 s unless stated):

- DERP path (smoothed round trip 630 ms): 1.6 s to 0.42 s in 2 of 3 runs,
  0.97 s in one.
- Middle path (240 ms): 0.59 s to 0.22 s.
- LAN: the first frame took 32 to 46 ms either way, and the 20 ms skip sent
  no packets.
- Cost on the WAN path (interval about 520 ms): 1.9 messages a second, 15 to
  17 socket reads a second, and 1.2 to 1.6% CPU against 0.4 to 0.8% without
  keep-warm, for the harness process that hosts both nodes (not a battery
  figure). Wire bytes could not be separated from the idle baseline; from
  packet counts, under about 0.6 KB/s (one small data packet and one ACK per
  message, each about 150 B after WireGuard and UDP).
- After 45 s idle: 1.60 to 1.68 s without keep-warm on the WAN path (the
  same as after 12 s), and 0.41, 0.42 and 0.98 s with it running the whole
  time. Middle path: 0.59 s without, 0.21 to 0.37 s with. A keep-warm that
  stopped after 30 s and then left 15 s of silence gave 3.40 to 3.46 s, about
  twice as slow as none: a time limit makes the next frame worse.
- At the 100 ms floor (45 s runs) the harness cost was 41 to 42 reads a second
  and 2.8 to 3.0% CPU against 0.6%. The 0.8 x timeout interval on the WAN
  path (about 520 ms) costs less.
