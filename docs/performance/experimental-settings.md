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

- Schedule (`StillScreenRefinement`): 300 ms after the last captured frame,
  2 re-encodes one frame interval apart. A new frame ends the refinement and
  starts a new wait.
- Runs only for Mirror and Extend (not Window view), on a hardware encoder,
  while the session could send a live frame (connected, admitted, video on),
  and not while the stream saves data. A backed-up pipeline (pending encodes,
  pending sends or a late delivery window) defers a re-encode without spending
  it.
- Stream Diagnostics counts the re-encodes as `sender.submit.still_refinement`.

Evidence (`tools/research/encoder-quality` streamlab, HEVC, 2560x1600,
18 Mbit/s, M2):

- Still text after fast typing: 33.4 dB edge PSNR without, 41.2 dB with, for
  about 120 KB per still period. Once the picture has converged a re-encode
  costs 3-7 KB.
- Trade-off: a re-encode holds the sender queue for one encode (about 12 ms at
  2560x1600). A new frame that arrives during one waits that long. With the
  300 ms wait and 2 repeats the first frame after stillness stayed at its p95
  baseline in every pattern tried, except keystrokes about 400 ms apart at
  Balanced priority (+4.7 ms p95). The research default (150 ms, 8 repeats)
  added 8-20 ms p95 and is not used.
