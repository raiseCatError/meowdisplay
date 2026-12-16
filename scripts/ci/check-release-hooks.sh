#!/bin/bash
# Release builds carry none of the Debug-only QA hooks (route and transport policies, network
# shaping, receipt gaps, the QA autopilot): their environment names, types and functions must
# not appear in any Mach-O inside the given app bundles, MeowTailnet.framework aside.
#
#   scripts/ci/check-release-hooks.sh APP...
set -euo pipefail
markers=(MEOW_QA_ MEOW_ROUTE_POLICY MEOW_TRANSPORT_POLICY QATestHooks QAAutopilot QAReceiptGap
         RouteTestPolicy qaShaper admitsInbound)
pattern=$(IFS='|'; echo "${markers[*]}")
status=0 checked=0
for app in "$@"; do
  while IFS= read -r -d '' file; do
    [[ "$file" == */MeowTailnet.framework/* ]] && continue
    file -b "$file" | grep -q 'Mach-O' || continue
    checked=$((checked + 1))
    if found=$(strings -a "$file" | grep -Eo "$pattern" | sort -u | tr '\n' ' ') && [[ -n "$found" ]]; then
      echo "::error::$file carries QA hooks: $found"
      status=1
    fi
  done < <(find "$app" -type f -print0)
done
(( checked > 0 )) || { echo "::error::no Mach-O files found in $*"; exit 1; }
echo "$checked Mach-O file(s) checked: no QA hooks"
exit "$status"
