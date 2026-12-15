#!/bin/bash
# Launches a built Mac app that embeds MeowTailnet.framework with integrated Tailscale at its default
# (off) and checks, from outside the process, that the option costs nothing until it is turned on:
# the framework is not mapped into the process, no Tailnet state directory exists, and the app
# logged nothing about Tailscale. Prints the process's memory and thread count for the record.
# Never turns the option on, so no node starts and nothing contacts Tailscale.
#
#   scripts/tailscale/launch-check.sh APP [SECONDS]    (default 15 s)
#
# For CI's throwaway runner: it runs the app as the current user, in that user's defaults and
# Application Support, and fails if they already have integrated Tailscale state.
set -euo pipefail
fail() { echo "error: launch-check: $*" >&2; exit 1; }
[[ $# -ge 1 && $# -le 2 ]] || { sed -n '8p' "$0" >&2; exit 2; }
app=$(cd "$1" && pwd)
seconds=${2:-15}
info="$app/Contents/Info.plist"
exe="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$info")"
bundle_id=$(plutil -extract CFBundleIdentifier raw "$info")
name=$(basename "$app")
[[ -d "$app/Contents/Frameworks/MeowTailnet.framework" ]] || fail "$name does not embed MeowTailnet: nothing to check"

state_dirs() {
  find "$HOME/Library/Application Support/MeowDisplay/Tailnet" \
    "$HOME/Library/Containers"/*/Data/Library/"Application Support"/MeowDisplay/Tailnet -maxdepth 0 2>/dev/null || true
}
enabled() { defaults read "$bundle_id" integratedTailscaleEnabled 2>/dev/null || echo unset; }
[[ -z "$(state_dirs)" ]] || fail "integrated Tailscale state already exists: $(state_dirs)"
[[ "$(enabled)" != 1 ]] || fail "$bundle_id already has integrated Tailscale turned on"

log=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/launch-check.XXXXXX")
started=$(date '+%Y-%m-%d %H:%M:%S')
"$exe" >"$log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -f "$log"' EXIT
sleep "$seconds"
kill -0 "$pid" 2>/dev/null || { tail -20 "$log" >&2; fail "$name exited within $seconds s"; }

# Every file the process has mapped (code included): the framework must not be among them.
mapped=$(lsof -p "$pid" -Fn 2>/dev/null | sed -n 's/^n//p') || true
[[ -n "$mapped" ]] || fail "could not list the files $name has open"
if grep -q 'MeowTailnet' <<<"$mapped"; then fail "$name loaded MeowTailnet with integrated Tailscale off"; fi
grep -q "$exe" <<<"$mapped" || fail "lsof did not list $name's own executable: the check would be blind"
rss_kib=$(ps -o rss= -p "$pid" | tr -d ' ')
threads=$(( $(ps -M -p "$pid" | wc -l) - 1 ))
[[ -z "$(state_dirs)" ]] || fail "$name created integrated Tailscale state with the option off: $(state_dirs)"
[[ "$(enabled)" != 1 ]] || fail "$name turned integrated Tailscale on by itself"

# The unified log for this process: nothing from or about Tailscale.
entries=$(log show --style syslog --start "$started" --predicate "processIdentifier == $pid" 2>/dev/null) ||
  fail "could not read the unified log"
mentions=$(grep -ciE 'tailscale|tailnet|MeowTailnet' <<<"$entries$(cat "$log")" || true)
(( mentions == 0 )) || { grep -iE 'tailscale|tailnet|MeowTailnet' <<<"$entries$(cat "$log")" | head -5 >&2; fail "$name logged $mentions Tailscale lines with the option off"; }

kill "$pid"
wait "$pid" 2>/dev/null || true
echo "ok $name launched with integrated Tailscale off for $seconds s: MeowTailnet not mapped, no state, no Tailscale log lines" \
  "($(wc -l <<<"$entries" | tr -d ' ') log lines); RSS $((rss_kib / 1024)) MiB, $threads threads"
