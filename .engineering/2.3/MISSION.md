# MeowDisplay 2.3 engineering mission

Owner brief, 2026-12-05. Objectives in strict priority order:

1. P0: make CI and testing much faster and more reliable.
2. P1: fix outstanding correctness, reliability, iPhone Duo and regression problems.
3. P1: performance, streaming quality, latency and resource use (use the Performance Lab, #123).
4. P2: optional integrated Tailscale connectivity (an app-scoped userspace node), with
   Tailscale's own interactive login. MeowDisplay's own pairing, identity pinning and input
   consent stay in force.
5. Keep compatibility with existing users, especially the released Android 2.0 receiver.

## Hard limits (from the brief and repository policy)

- No local simulators or emulators. No physical-device work. Do not ask the owner for device tests.
- Do not merge PRs, push to dev/main/release/*, force-push, change rulesets or repository settings,
  publish releases, run release-publish, submit to stores or deploy the website.
- Pushes go only to isolated development branches on `origin` (raiseCatError/meowdisplay).
  Draft PRs into `dev` are allowed for CI verification. Never push to `opendisplay-upstream`.
- Android is frozen: no features, no F-Droid, no release. Change it only to keep shared
  compatibility infrastructure working.
- Never run `xcodegen generate` or `./generate.sh` in the main checkout. Use `./generate-local.sh` there.
  Disposable worktrees on T7 may use `t7run xcodegen generate` (unsigned, nothing distributed).
- Build output, DerivedData and scratch go to T7 (`t7run`, `/Volumes/T7Tmp/ai-dev`, `/Volumes/XcodeBuilds`).
- Use Codex only for review, at meaningful boundaries (`codex review --base origin/dev`). Tell Codex
  never to boot simulators. Use no subagents (owner rule 2026-11-27).
- Add no AI attribution anywhere.

## Where things are

- Mission records: branch `mission/2.3` on origin, `.engineering/2.3/`.
  Local worktree: `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-mission`.
- CI redesign: branch `ci/23-validation-redesign`, worktree `/Volumes/T7Tmp/ai-dev/worktrees/meowdisplay/23-ci`.
- Baseline raw data: `/Volumes/T7Tmp/ai-dev/scratch/23-mission/ci-baseline/` (runs.json, jobs/, logs/).
  The analysis script is in `tools/ci_baseline_analyze.py`.
