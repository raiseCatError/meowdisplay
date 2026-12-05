# Handoff (read this first when resuming)

Last updated: 2026-12-05, session 1.

## State

- origin/dev = 83d3b467 (merge of #362). origin/main = a4e9f38d. Released: Mac 2.2.0, iOS 2.2.1
  (release/2.2.1@dbcb8069, no tag), Android 2.0.0 (tag v2.0.0).
- The main checkout `~/Projects/MeowDisplay` is on `feature/press-kit-2.0` with someone else's
  uncommitted changes. Leave it alone and work in T7 worktrees.
- Open PRs not created by this mission: #360 (docs promotion to main, owned by another automation)
  and #298 (Android clipboard bound).

## In progress

CI-02 and CI-03 on `ci/23-validation-redesign` (worktree
`/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-ci`). See DECISIONS.md D-001 to D-003.

## Next actionable task

Finish the tests.yml restructure and update the script tests (`python3 -m unittest discover -s
scripts/ci -p 'test_*.py'`). Push the branch, open a draft PR into dev, dispatch the full suite
(workflow_dispatch) and compare its timings with CI-BASELINE.md.
