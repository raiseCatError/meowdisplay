#!/usr/bin/env bash
# Resolves the Swift packages before anything is built, retrying only when the
# download itself failed.
#
# Sparkle ships as a binary target that SwiftPM downloads from GitHub. A single
# HTTP 502 there failed the post-2.2.0 Tests run on main (46713008925) while
# every test that ran had passed. SwiftPM checks the archive against the
# checksum in the package manifest, so a retry can't accept different content.
# Any other failure, a checksum mismatch included, fails at once.
#
# usage: resolve-packages.sh <cloned-source-packages-dir> <scheme>
set -uo pipefail

dir=${1:?cloned source packages directory}
scheme=${2:?scheme}
attempts=${RESOLVE_ATTEMPTS:-4}
delay=${RESOLVE_DELAY_SECONDS:-20}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# SwiftPM reports a binary download as badResponseStatusCode(N); Git, cloning a package, as
# "The requested URL returned error: N". Only 429 and 5xx statuses, and dropped connections, are retried.
transient='badResponseStatusCode\((429|5[0-9][0-9])\)|returned error: (429|5[0-9][0-9])|timed out|Could not resolve host|network connection was lost|Connection reset|specified hostname could not be found|RPC failed; curl (18|52|55|56|92)|early EOF|unexpected disconnect'
permanent='checksum|badResponseStatusCode\(4([01][0-9]|2[0-8]|[3-9][0-9])\)|returned error: 4([01][0-9]|2[0-8]|[3-9][0-9])'

for ((attempt = 1; attempt <= attempts; attempt++)); do
  if xcodebuild -resolvePackageDependencies \
      -project MeowDisplay.xcodeproj \
      -scheme "$scheme" \
      -clonedSourcePackagesDirPath "$dir" 2>&1 | tee "$log"; then
    exit 0
  fi
  if grep -Eiq "$permanent" "$log" || ! grep -Eiq "$transient" "$log"; then
    echo "::error::Package resolution failed for a reason a retry can't fix"
    exit 1
  fi
  if ((attempt < attempts)); then
    echo "::warning::Package download failed (attempt $attempt of $attempts); retrying in $((delay * attempt))s"
    sleep $((delay * attempt))
  fi
done
echo "::error::Package download still failing after $attempts attempts"
exit 1
