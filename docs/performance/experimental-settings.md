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
- These are Mac sender behaviours. Receivers need no update and see only
  ordinary video.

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
