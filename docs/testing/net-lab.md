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
