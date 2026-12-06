# Performance (PERF-01)

Status 2026-12-05. The Performance Lab (#123) protocol measures streaming on real hardware: a sender Mac,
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

## What needs hardware (owner)

#123 protocol v0 on a physical Mac + iPad/iPhone + Android pair: per-stage latency (capture, encode,
send, decode, present), frame pacing (stutter), and drops, with the build and network recorded.
