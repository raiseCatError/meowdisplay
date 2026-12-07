# Performance (PERF-01)

Status 2026-12-05, updated in session 2 (2026-12-06). The Performance Lab (#123) protocol measures streaming on real hardware: a sender Mac,
receivers, and a network. The mission may not connect devices, so no streaming number is recorded here.
The host-side leads below come from code reading and from the CI test timings.

## Lead 1: long calculator sheets grew quadratically (fixed in session 2, PR #371)

- Cause (dev 83d3b467): `CalculatorLanguage.normalize` ran `variables.filter { s.contains($0) }` for every
  line, and `evaluate` and the lexer each built `Set(context.variables.keys)`: O(n) per line, O(n²) a sheet.
- Fix (`fe2afb56`): `CalculatorNames` keeps the names keyed by their ICU `[\p{L}\p{N}_]+` leading run; a
  line looks up only the runs it contains, then keeps the `String.contains` check, so canonical-equivalence
  matching is unchanged. `CalculatorContext.define(_:as:)` maintains it.
- Measured (local, Xcode 27.1, Debug, `CalculatorScalingTests`, lines `v{i} = v{i-1} + 1`):

  | Lines | Before | After |
  | ---: | ---: | ---: |
  | 1,000 | 0.735 s | 0.274 s |
  | 4,000 | 6.68 s | 1.238 s |
  | 4,000 / 1,000 | 9.1 | 4.5 |

  The regression test fails above a ratio of 8 (it failed before the fix). The remaining growth is the
  evaluator's own per-line work and allocator noise, not name lookup.
- Equivalence: `CalculatorNamesTests` compares the index with a whole scan on 2,000 random sheets
  (combining marks, digits, underscores, names inside longer names). Mutation (keying by whole name) was
  caught (322 failures). The full macOS suite passed (4,677 tests).

## Lead 2: CI test-time wins (done, CI-05)

See CI-RESULTS.md and branch `test/23-fast-reconnect-tests`: three macOS unit tests no longer wait out
real reconnect, checkpoint and goodbye timers (about 75 to 80 s of the 274 s test phase).

## Lead 3: the receiver scanned every byte of every video frame (session 2, branch perf/23-streaming-bench)

- Cause (dev 83d3b467): `ReceiverFramePipeline.handleAnnexB` looked for 00 00 00 01 one byte at a time over the
  whole frame, on the receiver's per-frame path (iOS and the Mac Receiver).
- Fix (`39eb325f`): `Shared/AnnexBSplitter.swift`, which the pipeline now calls, jumps from zero byte to zero
  byte with `memchr`; positions holding any other byte can never start a start code, so the result is identical.
- Measured (`scripts/perf/annexb-bench.swift`, `swiftc -O`, this Mac, best of 5; frames are a telemetry prefix,
  SPS, PPS and a random slice with emulation prevention):

  | Frame | Before | After | Speed-up |
  | --- | ---: | ---: | ---: |
  | P-frame, 40 KB | 25.3 µs | 3.1 µs | 8.3× |
  | keyframe, 1.5 MB | 933 µs | 134 µs | 7.0× |
  | keyframe, 6 MB | 3.79 ms | 0.56 ms | 6.8× |

  Before: about 1.5 GB/s; after: about 10 to 12 GB/s including the copy of each unit. At 120 fps of 40 KB
  frames that is about 3 ms of CPU a second before and 0.4 ms after; a 6 MB keyframe no longer stalls the
  pipeline actor for almost 4 ms. Measured on Apple silicon (M-class); an A-series iPhone is slower in absolute
  terms, the ratio should hold (memchr is vectorized on both). Not measured on a device.
- Equivalence: `AnnexBSplitterTests` compares with the old scan (kept in the test) on edge cases and 3,000
  random zero-heavy frames, including slices with a nonzero start index. Mutation (the memchr length one byte
  short) was caught (584 failures).
- Not done: the length-prefix deframers (`drainFrames`, `QUICFrameAssembler.append`) are linear already (one
  copy per frame, one compaction per batch); no benchmark was written for them, and the end-to-end stages
  (capture, encode, network, decode, present) still need the #123 hardware protocol.

## What needs hardware (owner)

#123 protocol v0 on a physical Mac + iPad/iPhone + Android pair: per-stage latency (capture, encode,
send, decode, present), frame pacing (stutter), and drops, with the build and network recorded.

## Session 4: sender packaging (#373, 2c2df386)

`MacSender`'s encoder output built each frame by converting AVCC to Annex B into a growing `Data` (a
temporary `Data` per NAL unit), appending it to the telemetry prefix, then copying it behind the 4-byte length
prefix: about four copies of every encoded byte, with reallocation. `Mac/EncodedVideoFramePackager.swift`
measures the sample first and writes everything into one exact-size buffer.

`scripts/perf/sender-packaging-bench.swift` (`swiftc -O`, Apple silicon, best of 5, outputs checked equal):

| Sample | Before | After | Speed-up |
| --- | ---: | ---: | ---: |
| P-frame 40 KB, 1 slice | 4.0 µs | 1.1 µs | 3.6× |
| P-frame 40 KB, 4 slices | 5.1 µs | 1.2 µs | 4.2× |
| keyframe 1.5 MB, 1 slice | 130 µs | 23 µs | 5.6× |
| keyframe 1.5 MB, 8 slices | 131 µs | 24 µs | 5.5× |
| keyframe 6 MB, 1 slice | 570 µs | 100 µs | 5.5× |

Small next to encode time (milliseconds per frame), so this is CPU and allocation churn on the encoder
callback thread, not a latency claim. Also fixed: a non-contiguous `CMBlockBuffer` was read past its first
segment (now copied out first). Tests: `EncodedVideoFramePackagerTests` (old path kept as the reference, edge
cases, 2,000 random samples, contiguous and segmented `CMSampleBuffer`s, read back by `QUICFrameAssembler` +
`AnnexBSplitter`), 4/4 locally; two mutations caught. Not measured on a device.

Adaptive streaming: not started this session (no measured bottleneck to act on without the #123 hardware
protocol). The packaging and Annex-B work are the host-measurable per-frame costs found so far.

## Session 5: QUIC media frames were copied on every chunk (#379, da4d4c43)

`ReceiverFramePipeline.ingestQUICMedia` copied the channel's `QUICFrameAssembler` out of `mediaAssemblers`,
appended the chunk and wrote it back. While the dictionary still held the original, the assembler's `Data`
was shared, so each append copied every byte buffered so far (copy-on-write). A frame spanning k receive
chunks (256 KiB each) cost O(k²) bytes of copying on the receiver's pipeline actor. Fix: take the assembler
out (`removeValue`) before the append, so its buffer is uniquely referenced.

Measured with `scripts/perf/quic-media-assembly-bench.swift` (`swiftc -O`, Apple silicon host, real
`QUICFrameAssembler`, both call patterns, best of 5, per frame):

| Frame | Before | After | Speed-up |
| --- | ---: | ---: | ---: |
| P-frame 40 KB | 5.0 µs | 4.9 µs | 1.0× |
| keyframe 1.5 MB | 798 µs | 183 µs | 4.4× |
| keyframe 6 MB | 4.16 ms | 0.79 ms | 5.3× |

Host only. Not measured on a device: an iPad's absolute numbers differ, but the quadratic term is the same.
It applies only to QUIC sessions; TCP framing does not use the assembler. Test:
`testInterleavedPartialFramesOnTwoChannelsEachArriveWhole` (partial video and audio frames interleaved across
receives). CI builds and runs it. The local disk is below the build floor.

## Session 6: what is retained after a frame (#381, d2102a14), and what was checked without change

**#381 (stacked on #379, needs owner approval).** In place, removing a delivered frame's prefix keeps the
buffer's allocation. A 6 MB keyframe that straddles reads leaves 7,328 KiB allocated until the buffer next
drains (`malloc_zone_statistics`, T7 `scratch/23-mission/s6/qmem/`). The fix moves the remainder (at most the
chunk just appended) into a fresh buffer:

| Variant | Held after a 6 MB keyframe | 6 MB keyframe assembly |
| --- | ---: | ---: |
| dev (before #379) | n/a | 3.6-5.5 ms |
| #379 alone | 7,328 KiB | 1.00-1.04 ms |
| #379 + #381 | 1 KiB | 1.59-1.85 ms |
| reserve the declared length (rejected) | 64 KiB | 0.86 ms |

Rejected: reserving the declared length is faster, but a 4-byte header could then allocate up to 32 MiB
before any payload arrives. #381's test fails without the fix (2,637,824 bytes held).

**Checked, no change:**
- The TCP deframer copies once per frame; there is no quadratic term.
- Send backpressure is bounded: the queue has a byte cap, and the drop policy prefers non-keyframes.

**Adaptive bitrate, fps and resolution: not tuned.** The simulated traces show weak spots under jitter and
thermal ramps, but with no device trace there is no evidence that a change helps. That needs the #123
hardware protocol.
