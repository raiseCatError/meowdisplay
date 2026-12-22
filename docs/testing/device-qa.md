# Device QA: the Mac and a paired iPhone

Automated, repeatable checks of real sessions between this Mac and the owner's iPhone, including
genuine remote streaming while the phone stays on Wi-Fi for Xcode. One command per task:
`tools/device-qa/meowqa.py`. Development builds only; nothing here exists in Release.

This is the physical-device layer. It sits beside, and does not replace:

| Layer | Where | Runs |
| --- | --- | --- |
| Deterministic unit tests | `MacTests`, `tools/perf-lab/test_perf_lab.py` | CI on every PR |
| Simulator / Demo UI tests | `iOSUITests` (Demo, layout) | Hosted CI (`DuoUITests` plan) |
| Live UI tests | `iOSUITests/Live*Tests` (`MEOW_LIVE_SESSION_TESTS=1`) | By hand or by this harness |
| Device QA (this) | `tools/device-qa`, `LiveRemoteQATests`, `Mac/QAAutopilot.swift` | On request, never in CI |
| Streaming benchmarks | Performance Lab (`docs/performance/performance-lab.md`) | Inside device QA cases, or by hand |
| Transport and window experiments | `tools/net-lab` (`docs/testing/net-lab.md`): real libtailscale and DERP, shaped, no device | On the Mac, any time |

## Keep the owner's iPhone for what needs it

The iPhone is the owner's personal phone, so a device run takes it away from them. Run each question
on the cheapest layer that can answer it, and keep device runs short (`--cases`, a few minutes).
Announce a run before it starts, and stop at once if the owner needs the phone.

| Question | Layer |
| --- | --- |
| Window, receipts, outages, bandwidth steps, pane fairness, offered bitrate, Tailscale netstack and DERP behaviour | net-lab, then unit tests (`VideoDeliveryWindowTests`, `MacSenderPipelineStateTests`) |
| Protocol, hello, admission, route policy, transport selection, diagnostics | `MacTests` |
| Layout, panes, tabs, Stage Peek, Overview, controls, settings, navigation | Demo UI tests on hosted simulators |
| Wi-Fi radio timing, real receipt jitter, iPhone decode and presentation, thermal, touch and Natural Touch feel, the built-in node on iOS, Remote Access from another network, pairing between the real devices | The iPhone: `smoke`, then a few named cases |
| Release candidates | The iPhone: `smoke` plus the cases a change touches |

Never report net-lab or simulator numbers as iPhone performance.

## How it works

- **Route policy** (`Shared/RouteTestPolicy.swift`, Debug only). `MEOW_ROUTE_POLICY` =
  `automatic`, `local`, `remote`, `builtin` (the app's own Tailscale node) or `external` (a Tailscale
  app's tunnel). The same choice is in Settings ▸ Developer on both apps, for the life of the
  process. It is enforced on the real path, four times: the Mac refuses a dial on another route
  before it starts, and cuts a session whose live path turns out different; the receiver refuses an
  inbound connection on another route before adopting it (adopting would end the current session),
  and cuts one whose live path is different. A remote policy also stops the receiver's Bonjour
  advertisements and makes it knock over the tunnel at once. The receiver's Settings ▸ Developer ▸
  Route Policy shows the requested policy beside the actual route; both apps log
  `routePolicy: requested=… actual=… node=…` and every refusal as `routePolicy: REFUSED …`.
- **Transport** uses the existing per-device Network Transport setting; `MEOW_TRANSPORT_POLICY`
  (`auto`, `tcp`, `quic`) overrides it for one launch. Explicit QUIC through the built-in node is
  refused as before (the node carries TCP only), never silently TCP.
- **Mac autopilot** (`Mac/QAAutopilot.swift`, `MEOW_QA_DIR`). Turns Streaming Diagnostics on for the
  process, runs a Performance Lab start request unattended (opens the fixture window with the
  scenario's workload, answers the operator prompts, closes it after), and writes
  `journal.jsonl`: launch settings, session route and protocol, run phases. No names, addresses or
  account details.
- **iPhone side** (`iOSUITests/LiveRemoteQATests.swift`). Launches the app with the route policy,
  connects, reads Settings ▸ Developer ▸ Actual Route, holds the session while the Mac measures,
  then disconnects. When the harness runs it, a missing session is a failure, not a skip.
- **Network conditions** (`Shared/QATestHooks.swift`, `MEOW_QA_SHAPE`, Mac). A shaper inside the
  built-in Tailscale bridge, so only MeowDisplay's own built-in-Tailscale connections are affected:
  Xcode, `devicectl` and other apps keep the real Wi-Fi. Rate, one-way delay, jitter, a deep
  6 MiB buffer (the hidden buffer behind #388), rate steps and outages. It cannot drop bytes from
  a reliable stream; loss appears only as the stalls it causes. Results from it are emulated
  conditions on a real path, never cellular measurements.
- **Receipt gap** (`MEOW_QA_RECEIPT_GAP=start+duration`, iPhone): withholds video receipts
  (PROTOCOL.md 8.3) to test the sender's no-receipt behaviour.
- **Settings per launch**: the Mac's Streaming Priority comes from `-streamingPriority
  auto|preferLatency|preferFPS` launch arguments (the argument domain: read for that launch, never
  saved). Nothing the harness changes is written to either app's settings; `restore` relaunches
  the Mac app plainly and runs automatically at the end of `run` and on Ctrl-C.

The once-a-second `senderPipeline:` log line carries `rcpt(n p50 p95 max)`, the receipt round trips
that second (send to the receiver having the whole frame, plus the receipt's return, on one clock),
and `win(on out old base holds)`, the delivery window's state. These are the primary latency
evidence. They are not input-to-photon: presentation is in the Performance Lab bundle
(`presenter_queue_age_p95_ms`, receiver arrival and enqueue rates, frame-ID reads on the Metal
path).

## Commands

Start from a worktree with the generated project (`./generate-local.sh`), inside `t7run` for
anything that builds.

```bash
python3 -I tools/device-qa/meowqa.py preflight
```

```bash
t7run python3 -I tools/device-qa/meowqa.py build --src . --out /Volumes/XcodeBuilds/DerivedData/qa-N --number N --apps sender,iphone
```

```bash
python3 -I tools/device-qa/meowqa.py install --qa /Volumes/XcodeBuilds/DerivedData/qa-N/qa --rollback /Volumes/XcodeBuilds/QA/rollback-before-N --mac --iphone
```

```bash
python3 -I tools/device-qa/meowqa.py identity --qa /Volumes/XcodeBuilds/DerivedData/qa-N/qa
```

```bash
python3 -I tools/device-qa/meowqa.py run --suite smoke --xctestrun /Volumes/XcodeBuilds/DerivedData/qa-N/iphone/Build/Products/OpenSidecariOS_*.xctestrun --out /Volumes/XcodeBuilds/QA/results/N-smoke
```

Suites (`tools/device-qa/cases.json`): `smoke` (LAN and built-in Tailscale, about 8 minutes),
`routes` (every route policy, QUIC refusal), `latency` (three priorities, healthy and 8 Mbit/s,
rate steps, outages, receipt gap; about 40 minutes), `full`, `live` (the existing live XCUITests
under a Mac in QA mode with its route policy enforced: Home and Resume, Session Actions,
Overview, Mirror, Extend and Window View holds, Stage Peek, pane rotation), `demo` (Demo Mode
suites on the phone alone: settings, pane titles, Natural Touch and Classic, floating windows,
Stage Peek, the controls tour), `regression` (smoke, refusal, outage and receipt-gap cases, Home and
Session Actions, Demo smoke) and `comprehensive` (everything). `--cases a,b` picks cases, and a
rerun keeps finished cases unless `--rerun`. Each case folder holds `result.json`, the redacted
Mac log lines, `journal.jsonl`, the UI test's `ui.xcresult` and log, and the Performance Lab
bundle and report; `summary.md` and `results.json` cover the run.

Build only what changed: a Mac-only change needs `--apps sender`, and the installed iPhone app keeps
its build. `install` copies the app it replaces into `--rollback` first (and the phone's app data,
which includes the built-in Tailscale node key: keep that folder private), and refuses a Mac app
whose signing requirement differs from the installed one, or a phone whose app settings could not be
copied.

## Before a run

- The iPhone is unlocked, awake and on the same Apple ID/Xcode pairing (`preflight` checks).
  Auto-Lock interrupts long suites: set it to Never during a run, back afterwards (the owner's
  choice, on the phone).
- Both apps are signed in to Built-In Tailscale for `builtin` cases; the iPhone has the Mac's
  built-in address saved in Remote Access. `external` cases need the Tailscale app connected on
  both devices, otherwise they are BLOCKED.
- Nothing types or clicks on the Mac. The fixture window appears on the Mac's main display for
  the length of each run. Leave it uncovered and on the current Space: the Mac samples whether it
  can be seen, and a case whose trial had it hidden for more than 5% of the time is BLOCKED (its
  numbers would describe whatever covered it).

## Known limits

- The shaper covers the built-in Tailscale path only. LAN and Tailscale app paths run unshaped;
  Network Link Conditioner would shape the whole Mac, including Xcode's link to the phone, so it is
  not used.
- Direct versus relayed (DERP) built-in paths cannot be forced from the app; Tailscale chooses.
  Over the same Wi-Fi it is normally direct.
- Input-to-display delay is not measured: there is no camera in the loop.
- Window View and multi-pane scenarios need the phone to open panes; `LiveRemoteQATests` streams
  Mirror. The Performance Lab scenarios for them exist and can be added as cases once a pane-opening
  step is automated.
