#!/usr/bin/env bash
# finish-release-website.sh: records that meowdisplay.app serves a release and finishes its
# publication, when the website step of release-publish could not prove it.
#
# Why: Cloudflare Bot Fight Mode challenges GitHub-hosted runners on the site's HTML, JSON and
# XML (Security Events for run 43125145760; WAF skip rules can't exempt a path from it). The
# 2.2.0 publish run (46691919096) deployed release.json through the website's own pipeline, but
# its check got HTTP 403, so the record stayed "publication in progress, website failed".
#
# What it proves before anything is written. Every link is required; any gap stops with
# nothing recorded:
#  1. The release record says the publication is in progress and every required platform is
#     published (the website is what is left).
#  2. The GitHub Release v<version> is public, is still Latest (the website's Mac links follow
#     releases/latest), is tagged at the recorded candidate commit, and carries every artifact the
#     record lists, with GitHub's own sha256 digest for each.
#  3. The production site serves this version: either the runner reads release.json directly
#     (HTTP 200) and it equals the manifest the record generates (publishedAt aside), or, only
#     after a Cloudflare challenge, all of:
#       a. the website repository's branch HEAD files (saved by --site-evidence in the
#          read-only site-evidence job: that repository is private);
#       b. that HEAD's manifest is exactly what the release record generates (publishedAt aside);
#       c. production serves files Bot Fight Mode does not challenge (llms.txt, site.js)
#          byte-identical to that HEAD, so it serves this build and not an older or rolled-back one;
#       d. LIVE_RELEASE_SHA256, the approver's own fetch of production's release.json, equals
#          that HEAD's manifest byte for byte.
#     A 403 without a Cloudflare challenge fails with no fallback.
# Only then it records website-updated and finishes the publication. Safe to re-run. A refused run
# writes nothing: the expected manifest is generated from the fetched record in a scratch file.
# Known limit: after a challenge, the approver's hash and the evidence are taken before the approval;
# production rolling back to a build with byte-identical llms.txt and site.js inside that window
# would not be seen. Fetch the hash right before dispatching and approve promptly.
#
# Usage: finish-release-website.sh (--site-evidence DIR | --finish)
# Env:   VERSION (X.Y.Z), GITHUB_REPOSITORY, GH_TOKEN; --site-evidence: GH_TOKEN reads the website
#        repository; --finish: SITE_EVIDENCE_DIR, RELEASE_STATE_TOKEN, LIVE_RELEASE_SHA256 (needed
#        after a challenge), PROMOTION_PR (optional).
set -euo pipefail

mode=""
case "${1:-}" in
  --site-evidence) mode=site-evidence; evidence_out=${2:?--site-evidence needs an output directory} ;;
  --finish) mode=finish ;;
  *) echo "::error::usage: finish-release-website.sh (--site-evidence DIR | --finish)"; exit 1 ;;
esac
VERSION=${VERSION:?VERSION is required}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "::error::bad version '$VERSION'"; exit 1; }
REPO=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}
here="$(cd "$(dirname "$0")" && pwd)"
root="$here/../.."
state_cmd="release-state.sh"
command -v "$state_cmd" >/dev/null 2>&1 || state_cmd="$here/release-state.sh"
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/finish-website.XXXXXX")
trap 'rm -rf "$work"' EXIT
readonly PRODUCTION_PROBES="llms.txt site.js"

fetch_release_state() {
  git -C "$root" fetch -q --no-tags origin "+refs/heads/release-state:refs/remotes/origin/release-state"
}
fetch_release_state || { echo "::error::cannot fetch release-state"; exit 1; }
record=$(git -C "$root" show "origin/release-state:releases/$VERSION.json") || { echo "::error::no release record for $VERSION"; exit 1; }
candidate_sha=$(jq -r .candidate.sha <<< "$record")
[[ $candidate_sha =~ ^[0-9a-f]{40}$ ]] || { echo "::error::the record has no candidate commit"; exit 1; }

# The release's own frozen configuration, not this branch's.
candidate_config="$work/release-config.json"
git -C "$root" cat-file -e "$candidate_sha^{commit}" 2>/dev/null ||
  git -C "$root" fetch -q --no-tags origin "refs/heads/release/$VERSION" ||
  { echo "::error::cannot fetch candidate $candidate_sha"; exit 1; }
git -C "$root" show "$candidate_sha:.github/release-config.json" > "$candidate_config" ||
  { echo "::error::candidate $candidate_sha has no release config"; exit 1; }

site_repo=$(jq -r .website.repository "$candidate_config")
site_branch=$(jq -r '.website.branch // "main"' "$candidate_config")
[[ $site_repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && $site_branch =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "::error::bad website repository/branch"; exit 1; }
live_url=$(jq -r .website.liveUrl "$candidate_config")
[[ $live_url =~ ^(https://[A-Za-z0-9.-]+)/([A-Za-z0-9._/-]+\.json)$ ]] || { echo "::error::bad website.liveUrl '$live_url'"; exit 1; }
live_origin=${BASH_REMATCH[1]}
# The file's path in the website repository is website.manifestPath, release.json at the root when it is
# omitted: where update-website.sh, the normal publisher, writes it. The public URL is only what production
# is asked for.
manifest_path=$(jq -r '.website.manifestPath // "release.json"' "$candidate_config")
[[ $manifest_path =~ ^[A-Za-z0-9._/-]+\.json$ && $manifest_path != /* && $manifest_path != *..* ]] || { echo "::error::bad website.manifestPath '$manifest_path'"; exit 1; }

if [ "$mode" = site-evidence ]; then
  mkdir -p "$evidence_out"
  head=$(gh api "repos/$site_repo/commits/$site_branch" --jq .sha)
  [[ $head =~ ^[0-9a-f]{40}$ ]] || { echo "::error::cannot resolve $site_repo $site_branch"; exit 1; }
  for f in "$manifest_path" $PRODUCTION_PROBES; do
    mkdir -p "$evidence_out/$(dirname "$f")"
    gh api -H "Accept: application/vnd.github.raw" "repos/$site_repo/contents/$f?ref=$head" > "$evidence_out/$f"
  done
  printf '%s\n' "$head" > "$evidence_out/head"
  echo "✓ saved $site_repo@$head ($site_branch HEAD): $manifest_path $PRODUCTION_PROBES"
  exit 0
fi

: "${RELEASE_STATE_TOKEN:?RELEASE_STATE_TOKEN is required to write the release state}"
[[ ${PROMOTION_PR:-} =~ ^[0-9]*$ ]] || { echo "::error::PROMOTION_PR must be a pull request number"; exit 1; }
echo "=== Finish the website step of MeowDisplay $VERSION (candidate $candidate_sha) ==="

# 1. The record.
[ "$(jq -r .publication.stage <<< "$record")" = published ] && { echo "✓ $VERSION is already recorded as published; nothing to do"; exit 0; }
jq -e '.publication.stage == "in-progress"' <<< "$record" >/dev/null || {
  echo "::error::needs a publication in progress; the record says $(jq -c '{publication: .publication}' <<< "$record")"
  exit 1
}
# Read and checked before anything can be written: an unreadable or empty list fails closed.
required=$(jq -er '(.requiredPlatforms - (.excludedPlatforms // [])) | if length > 0 then .[] else error("no required platforms") end' <<< "$record") ||
  { echo "::error::cannot read the record's required platforms; nothing recorded"; exit 1; }
for p in $required; do
  [ "$(jq -r --arg p "$p" '.platforms[$p].stage' <<< "$record")" = published ] ||
    { echo "::error::$p is not recorded as published"; exit 1; }
done
echo "1. ✓ the record: publication in progress, every required platform published"

# 2. The GitHub Release.
release=$(gh api "repos/$REPO/releases/tags/v$VERSION") || { echo "::error::no GitHub release v$VERSION"; exit 1; }
[ "$(jq -r .draft <<< "$release")" = false ] || { echo "::error::release v$VERSION is still a draft"; exit 1; }
tag_sha=$(gh api "repos/$REPO/commits/v$VERSION" --jq .sha)
latest_tag=$(gh api "repos/$REPO/releases/latest" --jq .tag_name) || { echo "::error::cannot read the latest release"; exit 1; }
[ "$latest_tag" = "v$VERSION" ] || { echo "::error::the Latest release is $latest_tag, not v$VERSION: the website's Mac links would not serve $VERSION"; exit 1; }
[ "$tag_sha" = "$candidate_sha" ] || { echo "::error::v$VERSION is at $tag_sha, not the candidate $candidate_sha"; exit 1; }
want=$(jq -r '[.platforms.mac.artifacts[]? | "\(.name) sha256:\(.sha256)"] | sort | .[]' <<< "$record")
have=$(jq -r '[.assets[] | "\(.name) \(.digest)"] | sort | .[]' <<< "$release")
while IFS= read -r line; do
  [ -z "$line" ] || grep -qxF -- "$line" <<< "$have" || { echo "::error::release v$VERSION lacks recorded artifact [$line]"; exit 1; }
done <<< "$want"
echo "2. ✓ v$VERSION is public, Latest, at the candidate, and carries every recorded artifact with its recorded digest"

# The manifest the record generates, from a scratch copy: nothing is written to the release state.
printf '%s\n' "$record" > "$work/record.json"
"$here/meow-release" publish website-manifest "$work/record.json" --config "$candidate_config" --out "$work/expected-manifest.json" >/dev/null ||
  { echo "::error::cannot generate the expected manifest from the record"; exit 1; }

# 3. Production.
live_version=""
verify_via_evidence() {
  local dir=${SITE_EVIDENCE_DIR:-} head f got expected_sha
  [[ ${LIVE_RELEASE_SHA256:-} =~ ^[0-9a-f]{64}$ ]] || {
    echo "::error::live_release_sha256 is required here: fetch $live_url yourself and pass its sha256 (curl -fsSL $live_url | shasum -a 256); nothing recorded"
    exit 1
  }
  [ -n "$dir" ] && [ -f "$dir/head" ] || { echo "::error::no website evidence (SITE_EVIDENCE_DIR); nothing recorded"; exit 1; }
  head=$(cat "$dir/head")
  [[ $head =~ ^[0-9a-f]{40}$ ]] || { echo "::error::bad website HEAD in the evidence; nothing recorded"; exit 1; }
  echo "   website evidence: $site_repo $site_branch HEAD $head"
  [ "$(jq -S 'del(.publishedAt)' "$dir/$manifest_path")" = "$(jq -S 'del(.publishedAt)' "$work/expected-manifest.json")" ] ||
    { echo "::error::$site_repo@$head's $manifest_path is not what the release record describes; nothing recorded"; exit 1; }
  expected_sha=$(shasum -a 256 "$dir/$manifest_path" | cut -c1-64)
  [ "$expected_sha" = "$LIVE_RELEASE_SHA256" ] ||
    { echo "::error::your production $manifest_path sha256 $LIVE_RELEASE_SHA256 is not $site_branch@${head:0:12}'s $expected_sha; nothing recorded"; exit 1; }
  echo "   ✓ $site_branch's $manifest_path = the record's manifest; its sha256 = your production fetch"
  for f in $PRODUCTION_PROBES; do
    [ -f "$dir/$f" ] || { echo "::error::website evidence lacks $f; nothing recorded"; exit 1; }
    got=$(curl -sS --max-time 30 -o "$work/prod-$f" -w '%{http_code}' "$live_origin/$f?ts=$(date +%s)") || got=000
    [ "$got" = 200 ] || { echo "::error::production $live_origin/$f answered HTTP $got; unverified, nothing recorded"; exit 1; }
    cmp -s "$work/prod-$f" "$dir/$f" ||
      { echo "::error::production $live_origin/$f is not $site_branch@${head:0:12}'s (another build?); nothing recorded"; exit 1; }
    echo "   ✓ production $live_origin/$f = $site_branch@${head:0:12}"
  done
  live_version=$(jq -r .version "$dir/$manifest_path")
}

code=$(curl -sS --max-time 30 -D "$work/live.headers" -o "$work/live.json" -w '%{http_code}' "$live_url?ts=$(date +%s)") || code=000
if [ "$code" = 200 ]; then
  live_version=$(jq -r .version "$work/live.json" 2>/dev/null || echo none)
  [ "$(jq -S 'del(.publishedAt)' "$work/live.json" 2>/dev/null)" = "$(jq -S 'del(.publishedAt)' "$work/expected-manifest.json")" ] ||
    { echo "::error::$live_url is not what the release record describes (stale or another manifest); nothing recorded"; exit 1; }
  echo "3. ✓ $live_url read directly (version $live_version) and equal to the record's manifest"
elif [ "$code" = 403 ] && grep -qiE '^cf-mitigated:[[:space:]]*challenge' "$work/live.headers"; then
  echo "3. $live_url challenged this runner (Cloudflare Bot Fight Mode); proving production through evidence"
  verify_via_evidence
else
  echo "::error::$live_url answered HTTP $code without a Cloudflare challenge; nothing recorded"
  exit 1
fi
[ "$live_version" = "$VERSION" ] || { echo "::error::production serves '$live_version', not $VERSION; nothing recorded"; exit 1; }

echo "4. Recording the website and finishing the publication..."
"$state_cmd" "$VERSION" publish website-updated STATE --config "$candidate_config" --url "$live_url" --live-version "$live_version"
"$state_cmd" "$VERSION" publish finish STATE --config "$candidate_config" ${PROMOTION_PR:+--pr "$PROMOTION_PR"}
fetch_release_state
final=$(git -C "$root" show "origin/release-state:releases/$VERSION.json")
[ "$(jq -r .publication.stage <<< "$final")" = published ] ||
  { echo "::error::publication is '$(jq -r .publication.stage <<< "$final")', not published"; exit 1; }
echo "✓ MeowDisplay $VERSION publication finished: $(jq -c .website <<< "$final")"
