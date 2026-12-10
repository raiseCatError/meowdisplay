# net-lab: streaming experiments without a device

`tools/net-lab/run.sh` streams synthetic video over the apps' real built-in Tailscale path on one Mac,
with no phone and no screen capture. Two libtailscale nodes sign in to the local control server from
`scripts/tailscale/interop` (DERP and STUN on 127.0.0.1, no account, nothing leaves the Mac), and the DERP
relay sits behind a link model in `scripts/tailscale/interop/control/shaper.go`.

The run builds a probe from production files at git refs. `VideoDeliveryWindow` and `StreamingPriority`
come from the ref under test. `TailnetNode`, `TailnetRelay`, `TailnetLibrary` and `LibTailscaleNode` come from
`NETLAB_TAILNET_REF` (default `HEAD`). The only change to them is one line in `TailnetLibrary`, which
keeps `TS_DEBUG_ALWAYS_USE_DERP`; the script stops if that line changes. The capture tick and the
legacy send-completion gate (`pendingSends < 3`) are modelled in `tools/net-lab/probe/main.swift`.

## What it can and cannot tell you

It can answer questions about transport, buffering, receipts, the delivery window, outages, bandwidth
steps, offered bitrate and fairness between panes, on the real libtailscale netstack and DERP relay.
The bitrate can be far higher than a phone fixture offers.

It is not a measurement of any device, so never report its numbers as iPhone performance. It has no
capture, encoder, decoder, presentation or Wi-Fi radio. Radio sleeps are a model (`MEOW_SHAPE_JITTER`).

## Running it

```bash
export NETLAB_FRAMEWORK=".../MeowDisplay Dev.app/Contents/Frameworks/MeowTailnet.framework/MeowTailnet"
export NETLAB_GOROOT=.../go NETLAB_GOPATH=.../gopath NETLAB_WORK=/Volumes/T7Tmp/ai-dev/scratch/net-lab
printf "tailnet window balanced 40 1 6000\n" | MEOW_STEPS="15:pause8000" \
  tools/net-lab/run.sh origin/fix/23-receipt-silence outage 8000 30 256
```

- **Arguments:** `REF LABEL KBPS DELAY_MS QUEUE_KB`.
- **Case lines:** `ROUTE(tailnet|tcp) GATE(legacy|window) PRIORITY(latency|balanced|smooth) SECONDS STREAMS OFFERED_KBPS`.
- **`MEOW_STEPS`:** changes the rate at a given second (`10:4000`) or pauses everything (`15:pause8000`).
- **`MEOW_SHAPE_JITTER="every:min:max"`:** adds radio sleeps, seeded with `MEOW_SHAPE_SEED`.
- **Go:** `GOPROXY=off`, so the module cache must already hold `tailscale.com` (as `build-libtailscale.sh` leaves it).

Each case prints the delivered fps and Mbit/s, and frame age (p50, p95, max). It also prints holds
and their share of captures, ticks with the window off, frame age in the 10 s after an outage, and a
p50 age per 2 s.

## Results, 2026-12-10 (MacBook Air M2)

Receipt silence (#388 against #395), outage `15:pause8000`, 8 Mbit/s link, 6 Mbit/s offered, Balanced.
Median frame age per 2 s, after the outage:

| Window | Ages after the outage |
| --- | --- |
| #388 (`c0fd4f9b`) | 8469, 5390, 6315 ms, then 83 |
| #395 (`1b31f33b`) | 8058, 320, 259 ms, then 85 |

The first bucket holds frames that were already in flight when the outage began. With #388, the 5 s
hand-back refills the hidden buffer and replays about 6 s of stale video.

Latency priority under radio sleeps (`400:30:110`, 50 Mbit/s, 2 ms, 3 Mbit/s offered, 30 s):

| Gate | Delivered | Held | Age p95 |
| --- | --- | --- | --- |
| Legacy | 60.0 fps | 0% | 200 ms |
| Window, Smoothness | 58.3 fps | 3% | 113 ms |
| Window, Balanced | 52.8 fps | 12% | 98 ms |
| Window, Latency (slack 40 ms) | 41.1 and 42.5 fps | 32% and 29% | 91 and 90 ms |
| Experiment: Latency slack 60 ms | 47.1 fps | 22% | 104 ms |
| Experiment: Latency slack 80 ms | 51.6 and 51.1 fps | 14% and 15% | 93 and 94 ms |

With a 40 ms slack, every radio sleep longer than 40 ms holds captures. That costs about a fifth of the
frames for a few milliseconds of p95. The phone showed the same direction (about 20% held at Latency,
receipt p95 about 100 ms against a 7 ms base). Whether to change the slack is a product decision.

## Latency slack sweep, 2026-12-11 (#396)

Latency priority, 30 s per run, seed 3. A second seed was run for the standing-queue and two-pane links.

| Link | 40 ms | 60 ms | 80 ms | 100 ms |
| --- | --- | --- | --- | --- |
| Healthy (50 Mbit/s, 2 ms, 3 offered) | 60 fps, p95 9 | 60, 9 | 60, 9 | 60, 9 |
| Radio sleeps `400:30:110` | 39.7, 109 | 44.1, 104 | 48.4, 107 | 50.1, 111 |
| 4 Mbit/s, 30 ms, 6 offered | 25.5, 407 | 32.7, 348 | 33.4, 346 | 32.6, 348 |
| 2 MB standing queue, 6 Mbit/s, 8 offered | 29.3, 969 / 27.4, 1685 | 28.6, 1513 / 18.2, 2444 | 29.3, 1447 / 24.2, 1981 | 29.0, 1408 |
| Outage `12:pause6000`, recovery p95 | 917 | 1606 | 852 | 1159 |
| Two panes, 12 Mbit/s, sleeps | 22, 1583-2334 / 19-31, 480-616 | 22-28, 773-2048 / 24-27, 448-548 | 25-26, 1167-1639 / 18-19, 558-747 | 18-32, 395-582 |

The table shows fps and age p95 in ms. In the standing-queue and two-pane rows, the two seeds are separated by a slash (two-pane cells give the range over both panes). Standing-queue, two-pane and outage-recovery figures vary more between seeds than between settings.

With a queue of a couple of megabytes, frame age reaches 1–2.5 s at every slack, but only in the first 2–4 s. After that it settles at 130–150 ms. A trace (`MEOW_TRACE=1`) shows why: the window is off until the first receipt arrives, which takes about 1 s on this link. By then about 60 frames are queued, and that first, inflated round trip becomes the base until the queue drains. In the app the gap is longer, because the Mac asks for receipts only with its first periodic ping, about 2 s after connecting. #397 fixes this. The receiver advertises receipts in its hello, and the Mac asks at once and holds from the first frame. `NETLAB_ARMED=1` runs the probe that way. On the same link, Latency's p95 drops from 1.3–2.3 s to about 0.3 s, and Balanced's from 0.9–3.7 s to about 0.5 s (16 s runs, seeds 3, 5 and 11).
