# Performance (PERF-01)

Status 2026-12-05. The Performance Lab (#123) protocol measures streaming on real hardware: a sender Mac,
receivers, and a network. The mission may not connect devices, so no streaming number is recorded here.
The host-side leads below come from code reading and from the CI test timings.

## Lead 1: long calculator sheets grow quadratically (measured indirectly, not changed)

- Seen in CI-05 (run 1's test timings): a full evaluation of a 2,500-line sheet where every line assigns a
  variable took about 1.4 s, and the time grew faster than the line count.
- Cause (code reading, `Shared/CalculatorExpression.swift` on dev 83d3b467):
  `CalculatorLanguage.normalize` runs `variables.filter { s.contains($0) }` for every line (line 172),
  and `CalculatorExpression.evaluate` and the lexer each build `Set(context.variables.keys)` (lines 54, 69).
  With n assigned variables each line costs O(n) Unicode substring searches, so the sheet costs O(n²).
- Reach: incremental re-evaluation starts from the nearest checkpoint (stride `max(16, n/16)`), so an
  edit near the end of a long sheet costs at most one stride of lines, each still O(n).
  Typical sheets (tens of lines) are unaffected.
- Not changed: the filter's `String.contains` uses canonical equivalence, and the boundary regex that
  follows uses `\p{L}\p{N}_`. A faster whole-word index would have to keep both exactly. The gain is
  only for sheets with thousands of assignments. Recorded as an owner decision, not done.

## Lead 2: CI test-time wins (done, CI-05)

See CI-RESULTS.md and branch `test/23-fast-reconnect-tests`: three macOS unit tests no longer wait out
real reconnect, checkpoint and goodbye timers (about 75 to 80 s of the 274 s test phase).

## What needs hardware (owner)

#123 protocol v0 on a physical Mac + iPad/iPhone + Android pair: per-stage latency (capture, encode,
send, decode, present), frame pacing (stutter), and drops, with the build and network recorded.
