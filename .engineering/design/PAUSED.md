# Redesign paused (2026-12-15, owner)

Onboarding and the Standard interface redesign are paused and are **not part of 2.3**. The owner will
prepare recordings, screenshots and references for Rex, Yosei, Nimvo and other apps before resuming.

## Where everything is

| What | Where |
| --- | --- |
| Milestone branch (from the final 2.3 candidate 18eeb46f) | `redesign/standard-interface` |
| Draft PR, retargeted to the milestone | #413 (`design/unified-experience`, 94fe83f3) |
| Round-1 functional prototype (Astra 6.3) | `design/onboarding-journey` 70b7cd65, worktree `design-journey` |
| Concept branch for the next round (empty) | `design/standard-concepts` (this file), worktree `design-concepts` |
| Round-1 renders, build-and-render script | T7 `scratch/design/round3/` (`build.sh`, `renders/`, contact sheets) |
| Astra briefs and run scripts | T7 `scratch/design/astra63/` (`BRIEF-3.md` + `run3.sh` = the unrun creative-ownership round) |
| Interrupted round-2 edits (unverified) | T7 `scratch/design/astra63/round2-partial.patch`, `round2-partial/JourneyMenu.swift` |
| Collected public references | T7 `downloads/design-refs-2026-12-15/` (App Store screenshots of Rex, Yosei, Nimvo, Screens 5, Flighty, Halide, Moonlitt, Tide Guide; Yosei, Nimvo and Rex site media and films; frame sheets; site text) |

## Decisions already made by the owner

- Round-1 visuals are a functional prototype, not approved. Astra 6.3 at xhigh leads the visual design,
  explores three genuinely distinct directions, and iterates on real renders.
- Extend as the initial preview, Mirror equally reachable. Remote first-time pairing only with every
  security guarantee and explicit approval preserved. Back to Home keeps the session. Eventual
  interface names: Standard and Classic.

## To resume

Add the owner's references to `scratch/design/astra63/refs3/`, update `BRIEF-3.md` if needed, set the
start time in `run3.sh` (gpt-6.3-astra, xhigh, `--search`; never another model), run it, then build and
render with `scratch/design/round3/build.sh` pointed at `design-concepts`.
