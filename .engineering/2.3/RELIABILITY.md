# Correctness and reliability reconciliation (REL-01)

From the issue threads and dev history on 2026-12-05. Nothing in this file was reproduced on a device.

| Issue | State in code | What is still open |
| --- | --- | --- |
| #345 keyboard Backspace | Fixed by #351 (29387d41) and released in iOS 2.2.1 (public 2026-12-03) | The issue is still open. Owner action: close it as fixed in 2.2.1 |
| #358 Duo CI | Being fixed by this mission (PR #363, then the fold-snapshot change) | Measurement |
| #281 Duo upside-down portrait / Extend resolution | Audited 2026-12-05: the plist and every orientation mask allow all four orientations (PR #320 measured all eight observations on the Duo simulator). The resolution part has an in-app answer in Desktop Size (#285/#307) | **No code change found.** Physical check on the unfolded inner display with Rotation Lock off, live Extend and Settings open (PR #320's remaining acceptance) |
| #219 Mac quits after trust (2.0.0) | Fixed in 2.1, confirmed by a reporter on macOS 14.8 (2026-11-12) | Owner action: close it |
| #236 "Codes Match" beep | 2.1 explains the remote-control rejection. The security check is unchanged on purpose | Owner decision: close as intended behavior |
| #263 Bonjour discovery recovery | Option B (logging) on dev in #290 | Recovery itself is not implemented. Low priority |
| #92 pane outline desync | iOS #152, Android #289 | Physical check |
| #142 Streaming Profile flicker | iOS and Android parity (#288) | Physical check |
| #128 Mac-side Connect | Three causes fixed (#150 and others) | Physical Mac + iPhone check |
| #137 two-finger double-tap reset | #157 | Physical trial |
| #258 capture lifecycle | Static re-audit found no leak (2026-11-16) | **Host test added** on `fix/23-capture-recovery-test`: 100 seeded sequences of 300 starts, stops, rebuilds, newer starts and system stops; no stream is left running that nothing holds |
| #255 sleeping Mac | #268, #318 (Stay Awake with Lid Closed) in 2.2.0 | Physical QA recorded on the issue |
| #291 USB/LAN label | #313 in 2.2.0 | Two-Mac Thunderbolt check |

Conclusion: the code-level P1 work was #258 (a deterministic host test for capture recovery and release).
#281 needed no code change after the audit. Everything else waits on physical QA or an owner close/decision.
