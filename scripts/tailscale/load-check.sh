#!/bin/bash
# Runs load-check/main.swift, built with the apps' own loader (Shared/TailnetLibrary.swift), against
# built Mac apps: each app with the framework finds and loads it (and reports the memory and threads
# that costs), each app without it reports notInThisBuild, and a damaged, wrong-platform or
# incomplete framework binary is a failure value, never a crash. Starts no Tailscale node.
#
#   scripts/tailscale/load-check.sh OUT_DIR --present APP... [--absent APP...]
#
# OUT_DIR holds MeowTailnet.xcframework (its iOS slice is the wrong-platform case). Each check runs
# on arm64, and on x86_64 too when this Mac can run Intel code (Rosetta); without Rosetta that is
# reported, and the x86_64 slice is still checked statically by verify-framework.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
fail() { echo "error: load-check: $*" >&2; exit 1; }
[[ $# -ge 3 ]] || { sed -n '7p' "$0" >&2; exit 2; }
out=$(cd "$1" && pwd)
shift
present=() absent=() list=
for arg in "$@"; do
  case "$arg" in
    --present) list=present ;;
    --absent) list=absent ;;
    *) [[ -n "$list" ]] || fail "name --present or --absent before $arg"
       if [[ $list == present ]]; then present+=("$arg"); else absent+=("$arg"); fi ;;
  esac
done
(( ${#present[@]} > 0 )) || fail "no app to check with the framework"

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/load-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
# The module cache goes with the scratch files (swiftc's default is in the user's cache folder).
for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" -module-cache-path "$work/modules" \
    "$root/Shared/TailnetLibrary.swift" "$here/load-check/main.swift" -o "$work/load-check-$arch"
done
lipo -create "$work"/load-check-arm64 "$work"/load-check-x86_64 -output "$work/load-check"

archs=(arm64)
if arch -x86_64 /usr/bin/true 2>/dev/null; then archs+=(x86_64); else echo "note: no Rosetta here: x86_64 is checked statically only"; fi

# A damaged binary, another platform's slice, and a library without the whole C API.
head -c 65536 "$out/MeowTailnet.xcframework/macos-arm64_x86_64/MeowTailnet.framework/Versions/A/MeowTailnet" > "$work/truncated"
cp "$out/MeowTailnet.xcframework/ios-arm64/MeowTailnet.framework/MeowTailnet" "$work/ios-slice"
printf 'int tailscale_new(void){return 1;}\nint tailscale_start(int h){return 0;}\n' > "$work/partial.c"
xcrun clang -dynamiclib -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 "$work/partial.c" -o "$work/partial.dylib"

for arch in "${archs[@]}"; do
  run=(arch "-$arch" "$work/load-check")
  for app in "${present[@]}"; do "${run[@]}" present "$(cd "$app" && pwd)" || fail "$app ($arch)"; done
  for app in "${absent[@]}"; do "${run[@]}" absent "$(cd "$app" && pwd)" || fail "$app ($arch)"; done
  "${run[@]}" broken "$work/truncated"
  "${run[@]}" broken "$work/ios-slice"
  "${run[@]}" missing-symbol "$work/partial.dylib"
done
echo "ok load-check: ${#present[@]} with, ${#absent[@]} without, on ${archs[*]}"
