#!/usr/bin/env ruby
# frozen_string_literal: true

# Fails if MeowDisplay's release, store and repository workflows stop being
# fail-closed. Runs in the Tests workflow (`release-tooling`); stdlib only.
# Each rule names the incident it prevents (RELEASE.md, BRANCHING.md):
#
#  Every workflow
#   - top-level `permissions: {}` or read-only; every job declares its own;
#   - every action pinned to a commit SHA (release-relevant workflows);
#   - no `${{ inputs.* }}` / `${{ github.event.* }}` expanded inside a script;
#   - no workflow changes the default branch, rulesets, environments or
#     secrets (unauthorized repository changes);
#   - no workflow fetches or pushes tags except the release's own (tag
#     namespace collisions), and none merges or cherry-picks the external
#     reference.
#  Secrets and environments
#   - secrets only in jobs bound to an environment, and that environment's
#     check-environment.sh runs before the first secret is used (a missing
#     environment silently becomes an unprotected one);
#   - a GitHub App token is minted only in such a job, after the check.
#   - no such job installs from a mutable source (brew, pip, npm, gem, go install), and every
#     workflow takes XcodeGen from the pinned scripts/ci/install-xcodegen.sh.
#  Release pipeline
#   - release-candidate.yml: push to release/** only, first step rejects any
#     other ref, records the candidate before building, never publishes;
#   - platform workflows (release-mac/ios/android.yml): workflow_call only,
#     never publish, never submit or release in a store; Mac checks the
#     Sparkle key and build-number ordering before signing, and keeps the
#     staged DMGs and feeds 30 days;
#   - release-publish.yml: dispatch only, guarded to release/<version> at the
#     candidate commit; tags, releases and assets are touched only by its
#     publish-mac job (release-publish environment, reviewer check unless both
#     auto switches are set), after the gate (`publish start`), as draft ->
#     byte check -> Latest -> live check with revert;
#   - a resume (`resume: true`) needs release-publish's approval
#     (authorize-resume) and live re-verification (verify-resume) before any
#     store version is released; verify-stores confirms approvals live;
#   - release-pr.yml: release-please only there, App token from the release-pr
#     environment, skip-github-release, targets the release branch it runs on;
#   - release-monitor.yml and the other scheduled workflows run on a schedule
#     only behind their enabling repository variable.
#  External reference
#   - reference-sync.yml: no secrets, `--no-tags`, only reference/opendisplay
#     is pushed (sync-reference.sh), never forced;
#   - reference-intake.yml: read-only.
# Usage: ruby check-release-workflows.rb [workflows dir]   (default: .github/workflows)
require "yaml"

DIR = ARGV[0] || File.expand_path("../../.github/workflows", __dir__)
SYNC_SCRIPT = ARGV[1] || File.expand_path("../reference/sync-reference.sh", __dir__)
@errors = []

# The workflows are UTF-8 whatever the runner's locale says.
Encoding.default_external = Encoding::UTF_8

def err(file, msg)
  @errors << "#{file}: #{msg}"
end

def load(name)
  path = File.join(DIR, name)
  return err(name, "missing") && nil unless File.exist?(path)

  YAML.safe_load(File.read(path), aliases: false)
end

def triggers(doc)
  on = doc["on"] || doc[true]
  on.is_a?(Hash) ? on : Array(on).map { |t| [t, nil] }.to_h
end

def steps(job)
  job["steps"] || []
end

# A step's commands without their comments: a rule that requires a command must not be satisfied by
# a commented-out copy of it (review R-017 Medium 3). Drops comment lines and an unquoted ` #` to the
# end of a line; a reading aid for the rules below, not a shell parser.
def strip_comments(text)
  text.lines.map do |line|
    next "\n" if line.lstrip.start_with?("#")

    quote = nil
    cut = nil
    prev = " "
    line.each_char.with_index do |c, i|
      if quote
        quote = nil if c == quote && !(quote == '"' && prev == "\\")
      elsif c == "'" || c == '"'
        quote = c
      elsif c == "#" && prev.match?(/\s/)
        cut = i
        break
      end
      prev = c
    end
    cut ? "#{line[0...cut].rstrip}\n" : line
  end.join
end

def run_text(step)
  strip_comments(step["run"].to_s)
end

def env_name(job)
  job["environment"].is_a?(Hash) ? job["environment"]["name"] : job["environment"]
end

def uses_secrets?(obj)
  obj.to_s.match?(/secrets\.(?!GITHUB_TOKEN\b)/)
end

def needs(job)
  Array(job["needs"])
end

def transitive_needs(jobs, id, seen = [])
  needs(jobs[id]).each do |n|
    next if seen.include?(n)

    seen << n
    transitive_needs(jobs, n, seen) if jobs[n]
  end
  seen
end

# Creating or moving tags and releases; a read-only `git ls-remote --tags`
# (does the tag exist?) is not publishing.
PUBLISHING = %r{\bgh release (create|edit|upload|delete)\b|\bgit tag\b|\bgit (push|fetch)\b[^\n]*(refs/tags|--tags\b)}.freeze
STORE_ACTIONS = /\bpublish (stores|start)\b|submit_for_review|upload_to_app_store|appStoreVersionReleaseRequests/.freeze
REPO_ADMIN = %r{gh api[^\n]*-X\s*(PUT|PATCH|POST|DELETE)[^\n]*(rulesets|environments|secrets|default_branch)|gh (secret|variable) set|gh repo edit|default[_-]branch\s*=}i.freeze
REFERENCE_MERGE = %r{(git (merge|cherry-pick|rebase)[^\n]*reference)|(gh pr (create|merge)[^\n]*reference/opendisplay)}.freeze

RELEASE_WORKFLOWS = %w[release-candidate.yml release-mac.yml release-ios.yml release-android.yml release-publish.yml
                       release-pr.yml release-dry-run.yml release-monitor.yml release-state-access.yml
                       recover-mac-release.yml finish-release-website.yml].freeze
SCHEDULE_SWITCHES = { "release-monitor.yml" => "RELEASE_AUTOMATION", "reference-sync.yml" => "REFERENCE_SYNC",
                      "repository-guard.yml" => "REPOSITORY_GUARD" }.freeze

def read_only?(perms)
  perms.is_a?(Hash) && perms.values.all? { |v| %w[read none].include?(v) }
end

# An entry point a rule below requires must run, and its failure must fail the job: the checker
# reads text, so a required step that could be skipped (if:), ignored (continue-on-error), run by
# a shell without -e, or masked (|| true, set +e) would satisfy it without doing anything (review
# R-011 Medium 7). GitHub runs a step with `bash -e`; one with a pipeline and more than one command
# must also start with `set -euo pipefail`, or a failure inside the pipeline would be ignored.
MASKED = /\|\|\s*(\{\s*)?(true\b|:(?![\w-])|exit(\s+0)?\s*(?=$|[;)}&|]))|\bset\s+\+[a-z]*e/
def unconditional?(step)
  return false if step.key?("if") || step.key?("continue-on-error") || !step["run"]
  return false if step.key?("shell") && step["shell"] != "bash"

  text = run_text(step)
  return false if text.match?(MASKED)

  commands = text.lines.map(&:strip).reject { |l| l.empty? || l.start_with?("#") }
  commands.size <= 1 || commands.first == "set -euo pipefail" || commands.none? { |c| c.match?(/(?<!\|)\|(?!\|)/) }
end

def require_unconditional(name, id, step, what)
  err(name, "job #{id}: #{what} must run unconditionally (no if, continue-on-error, shell override or masking)") unless unconditional?(step)
end

def common(name, doc, pin: true)
  perms = doc["permissions"]
  err(name, "top-level permissions must be {} or read-only") unless read_only?(perms)
  doc.fetch("jobs", {}).each do |id, job|
    # With `permissions: {}` at the top, every job states what it needs.
    err(name, "job #{id} must declare permissions") if perms == {} && !job.key?("permissions") && !job.key?("uses")
    steps(job).each do |s|
      if pin && (u = s["uses"]) && u !~ /@[0-9a-f]{40}\z/
        err(name, "job #{id}: #{u} is not pinned to a commit SHA")
      end
      text = run_text(s)
      err(name, "job #{id} step '#{s['name']}': pass inputs through env, not ${{ }} inside run") if text.match?(/\$\{\{\s*(inputs|github\.event)\./)
      err(name, "job #{id}: changes repository settings (#{text[REPO_ADMIN]})") if text.match?(REPO_ADMIN)
      err(name, "job #{id}: merges or proposes the external reference into MeowDisplay") if text.match?(REFERENCE_MERGE)
    end
  end
end

# Secrets only behind a checked environment; App tokens likewise.
def secrets_behind_environments(name, doc, allowed)
  doc.fetch("jobs", {}).each do |id, job|
    secret_idx = steps(job).index { |s| uses_secrets?(s) }
    token_idx = steps(job).index { |s| s["uses"].to_s.start_with?("actions/create-github-app-token@") }
    first = [secret_idx, token_idx].compact.min
    next unless first

    env = env_name(job)
    unless allowed.include?(env)
      err(name, "job #{id} uses secrets outside an allowed environment (#{env.inspect})")
      next
    end
    check = steps(job).index { |s| run_text(s).include?("check-environment.sh #{env}") }
    err(name, "job #{id} must run check-environment.sh #{env} before using secrets") unless check && check < first
    next unless check

    require_unconditional(name, id, steps(job)[check], "check-environment.sh #{env}")

    # A step that still runs after a failed check (always(), !cancelled(), failure()) would
    # hand the secrets to an environment the check just found unprotected: it must also
    # require the check's success.
    check_id = steps(job)[check]["id"]
    steps(job).each_with_index do |s, i|
      next if i <= check
      next unless uses_secrets?(s) || s["uses"].to_s.start_with?("actions/create-github-app-token@")
      cond = s["if"].to_s
      next unless cond.match?(/always\(\)|cancelled\(\)|failure\(\)/)
      next if check_id && cond.match?(/steps\.#{Regexp.escape(check_id)}\.outcome\s*==\s*'success'/)

      err(name, "job #{id} step '#{s['name'] || s['uses']}' uses secrets even when check-environment.sh failed " \
                "(give the check an id and require steps.<id>.outcome == 'success')")
    end
  end
  # Job-level env is visible to every step, the environment check included.
  doc.fetch("jobs", {}).each do |id, job|
    err(name, "job #{id} exposes secrets in job-level env; pass them to the steps that need them") if uses_secrets?(job["env"])
  end
end

def no_publishing(name, doc)
  doc.fetch("jobs", {}).each do |id, job|
    steps(job).each do |s|
      text = run_text(s)
      err(name, "job #{id} publishes (#{text[PUBLISHING]}); only release-publish.yml may") if text.match?(PUBLISHING)
      err(name, "job #{id} touches a store's review or release; only the monitor and publish workflows may") if text.match?(STORE_ACTIONS)
    end
  end
end

def only_trigger(name, doc, *allowed)
  keys = triggers(doc).keys
  err(name, "must run only on #{allowed.join(' / ')}, has #{keys.inspect}") unless !keys.empty? && (keys - allowed).empty?
end

def release_ref_guard?(step, version_from_input:)
  text = run_text(step)
  return false unless text.include?("exit 1")

  if version_from_input
    text.include?('"refs/heads/release/$VERSION"')
  else
    text.include?("refs/heads/release/") && text.include?('[0-9]+\.[0-9]+\.[0-9]+')
  end
end

# A workflow or job default shell other than bash would run every step the rules below require with
# a shell they don't account for (review R-017 Medium 3).
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next unless (doc = load(name))

  shells = [["the workflow", doc.dig("defaults", "run", "shell")]]
  doc.fetch("jobs", {}).each { |id, job| shells << ["job #{id}", job.is_a?(Hash) ? job.dig("defaults", "run", "shell") : nil] }
  shells.each do |where, shell|
    err(name, "#{where} sets the default shell to #{shell.inspect}; leave it to bash") if shell && shell != "bash"
  end
end

# MARK: - Release candidate

if (doc = load("release-candidate.yml"))
  name = "release-candidate.yml"
  common(name, doc)
  on = triggers(doc)
  err(name, "must run only on push to release/**") unless on.keys == ["push"] && on["push"] == { "branches" => ["release/**"] }
  plan = doc["jobs"]["plan"]
  if plan.nil?
    err(name, "missing the plan job")
  else
    err(name, "plan's first step must reject any ref but release/X.Y.Z") unless release_ref_guard?(steps(plan).first || {}, version_from_input: false)
    text = steps(plan).map { |s| run_text(s) }.join("\n")
    err(name, "plan must record the candidate SHA before anything builds") unless text.include?('candidate STATE --sha "$GITHUB_SHA"')
    err(name, "plan must refuse a version whose tag exists") unless text.include?("refs/tags/v$version")
  end
  %w[mac ios android].each do |p|
    job = doc["jobs"][p]
    err(name, "job #{p} must call release-#{p}.yml after plan") unless job && job["uses"] == "./.github/workflows/release-#{p}.yml" && needs(job).include?("plan")
  end
  err(name, "a newer push must cancel the older candidate's run") unless doc.dig("concurrency", "cancel-in-progress") == true
  # A platform the release config excludes (excludedPlatforms) is never built
  # or uploaded: the plan asks the release library, and the job is skipped.
  plan_text = plan ? steps(plan).map { |s| run_text(s) }.join("\n") : ""
  unless plan_text.include?("meow-release builds android --config .github/release-config.json") &&
         plan&.dig("outputs", "android").to_s.include?("steps.plan.outputs.android")
    err(name, "plan must export whether the release config builds Android (meow-release builds android)")
  end
  unless doc.dig("jobs", "android", "if").to_s.strip == "needs.plan.outputs.android == 'true'"
    err(name, "the android job must be skipped when the release config excludes Android")
  end
  no_publishing(name, doc)
end

# release-android.yml refuses an excluded release itself, before any token,
# secret or build, whoever calls it.
if (doc = load("release-android.yml"))
  first = steps(doc.dig("jobs", "check") || {}).find { |s| s["run"] || s["uses"].to_s.include?("create-github-app-token") }
  unless first && run_text(first).include?("meow-release builds android") && run_text(first).include?("exit 1")
    err("release-android.yml", "check must refuse a release that excludes Android before anything else")
  end
end

{ "release-mac.yml" => %w[release-build release-state], "release-ios.yml" => %w[ios-upload release-state],
  "release-android.yml" => %w[android-upload release-state] }.each do |name, envs|
  next unless (doc = load(name))

  common(name, doc)
  only_trigger(name, doc, "workflow_call")
  secrets_behind_environments(name, doc, envs)
  no_publishing(name, doc)
end

if (mac = load("release-mac.yml"))
  name = "release-mac.yml"
  jobs = mac["jobs"]
  err(name, "sign must come after key-continuity") unless transitive_needs(jobs, "sign").include?("key-continuity")
  kc = steps(jobs["key-continuity"] || {}).map { |s| run_text(s) }.join("\n")
  %w[SENDER_FEED RECEIVER_FEED].each do |feed|
    unless kc.include?(%(check-build-number.sh "$VERSION" "$LIVE_FEED_BASE/$#{feed}"))
      err(name, "key-continuity must check the build number against the live feeds (#{feed})")
    end
  end
  err(name, "key-continuity must check the Sparkle key against the published apps") unless kc.include?("check-sparkle-key.sh")
  %w[verify-artifacts verify-feeds].each do |v|
    err(name, "#{v} must see no secrets and no environment") if jobs[v] && (uses_secrets?(jobs[v]) || jobs[v]["environment"])
  end
  jobs.each do |id, job|
    steps(job).each do |s|
      next unless s["uses"].to_s.start_with?("actions/upload-artifact@")

      artifact = s.dig("with", "name").to_s
      if (artifact.start_with?("dmg-") || artifact == "feeds") && s.dig("with", "retention-days").to_i < 30
        err(name, "job #{id}: staged #{artifact} must be kept 30 days (store review takes days)")
      end
    end
  end
  err(name, "record must depend on verify-feeds") unless needs(jobs["record"] || {}).include?("verify-feeds")
  # Integrated Tailscale: the shipped DMGs' MeowTailnet is compared with a reference copy staged from
  # tailnet-framework's archive by its digest, before the DMGs are verified (review R-009 High 2).
  va = steps(jobs["verify-artifacts"] || {}).map { |s| run_text(s) }
  stage = va.index { |t| t.include?("verify-framework.sh") && t.include?('MEOW_TAILNET_REFERENCE=$reference" >> "$GITHUB_ENV"') && t.include?("shasum -a 256 -c") }
  verify = va.index { |t| t.include?("verify-mac-artifact.sh") }
  unless needs(jobs["verify-artifacts"] || {}).include?("tailnet-framework") && stage && verify && stage < verify
    err(name, "verify-artifacts must stage the verified MeowTailnet reference (from tailnet-framework, by digest) before verifying the DMGs")
  end
  va_steps = steps(jobs["verify-artifacts"] || {})
  require_unconditional(name, "verify-artifacts", va_steps[stage], "staging the MeowTailnet reference") if stage
  require_unconditional(name, "verify-artifacts", va_steps[verify], "verifying the DMGs") if verify
  # Publication's exception is bound to the bytes verify-artifacts checked (review R-011 Medium 2): that
  # step writes their digests after verifying them, and the job uploads exactly that file.
  digests = verify && run_text(va_steps[verify])
  written = digests && digests.index('shasum -a 256 "dist/$SENDER_DMG" "dist/$RECEIVER_DMG" > "$RUNNER_TEMP/mac-verified/verified-dmgs.sha256"')
  upload = va_steps.index { |x| x["uses"].to_s.start_with?("actions/upload-artifact@") && x.dig("with", "name") == "mac-verified-dmgs" }
  unless written && written > digests.rindex("verify-mac-artifact.sh") && upload && upload > verify &&
         va_steps[upload].dig("with", "path") == "${{ runner.temp }}/mac-verified/verified-dmgs.sha256" && !va_steps[upload].key?("if")
    err(name, "verify-artifacts must write the digests of the DMGs it verified, after verifying them, and upload them as mac-verified-dmgs")
  end
  # The release state records only what verify-artifacts and verify-feeds checked.
  rec = jobs["record"] || {}
  rtext = steps(rec).map { |x| run_text(x) }
  bound = rtext.index { |t| t.include?('"$SENDER_SHA256" "dist/$SENDER_DMG" "$RECEIVER_SHA256" "dist/$RECEIVER_DMG"') && t.include?("shasum -a 256 --strict -c -") }
  recorded = rtext.index { |t| t.include?("--artifact") }
  rstep = bound && steps(rec)[bound]
  unless needs(rec).include?("verify-artifacts") && bound && recorded && bound <= recorded &&
         rstep.dig("env", "SENDER_SHA256") == "${{ needs.verify-artifacts.outputs.sender_sha256 }}" &&
         rstep.dig("env", "RECEIVER_SHA256") == "${{ needs.verify-artifacts.outputs.receiver_sha256 }}" &&
         rtext[bound].index("shasum -a 256 --strict -c -") < rtext[bound].index("--artifact").to_i
    err(name, "record must check the DMGs against verify-artifacts' digests before recording them")
  end
end

# MARK: - iOS: built, then verified on a runner of its own, then uploaded

if (ios = load("release-ios.yml"))
  name = "release-ios.yml"
  jobs = ios["jobs"]
  build, verify_ipa, upload = jobs["build"], jobs["verify-ipa"], jobs["upload"]
  if build.nil? || verify_ipa.nil? || upload.nil?
    err(name, "the iOS candidate must be built (build), verified (verify-ipa) and uploaded (upload) in separate jobs")
  else
    btext = steps(build).map { |x| run_text(x) }.join("\n")
    err(name, "build must build and sign, not upload") if btext.match?(/upload_verified_ipa|upload_to_testflight|\baltool\b|\bpilot\b/)
    bgo = steps(build).find { |x| run_text(x).include?("bundle exec fastlane ios build_candidate") }
    err(name, "build must run fastlane ios build_candidate") unless bgo
    # The build holds the signing credentials only: the App Store Connect key, which can upload, is
    # in number (the build number) and upload alone (review R-017 Medium 1).
    asc = /secrets\.APP_STORE_CONNECT_/
    err(name, "build must not hold the App Store Connect key") if build.to_s.match?(asc)
    number = jobs["number"]
    ntext = steps(number || {}).map { |x| run_text(x) }.join("\n")
    unless number && ntext.include?("bundle exec fastlane ios next_build_number") && !number.to_s.match?(/secrets\.(MATCH_|DEVELOPMENT_TEAM)/) &&
           !ntext.match?(/build_candidate|build_app|\bmatch\b|xcodebuild|upload_verified_ipa|upload_to_testflight/) &&
           number.dig("outputs", "build").to_s.match?(/\A\$\{\{ steps\.[\w-]+\.outputs\.build \}\}\z/)
      err(name, "number must look up the build number (fastlane ios next_build_number) with the App Store Connect key only")
    end
    unless needs(build).include?("number") && bgo && bgo.dig("env", "APP_BUILD_NUMBER") == "${{ needs.number.outputs.build }}"
      err(name, "build must build with number's build number (APP_BUILD_NUMBER)")
    end
    jobs.each do |id, j|
      next if %w[number upload].include?(id)

      err(name, "job #{id} must not hold the App Store Connect key; only number and upload may") if j.to_s.match?(asc)
    end
    ipa_up = steps(build).find { |x| x["uses"].to_s.start_with?("actions/upload-artifact@") && x.dig("with", "name") == "ios-ipa" }
    unless ipa_up && ipa_up["id"] && build.dig("outputs", "ipa_artifact_id") == "${{ steps.#{ipa_up['id']}.outputs.artifact-id }}"
      err(name, "build must upload the IPA as ios-ipa and export its artifact id")
    end
    # verify-ipa: no credentials, the IPA by artifact id, a reference of its own staged by digest, then the check.
    if uses_secrets?(verify_ipa) || verify_ipa["environment"] || verify_ipa["permissions"] != { "contents" => "read" } ||
       verify_ipa.to_s.include?("create-github-app-token")
      err(name, "verify-ipa must hold no credential: no environment, secret, App token or write permission")
    end
    vsteps = steps(verify_ipa)
    vtext = vsteps.map { |x| run_text(x) }
    by_id = vsteps.index { |x| x["uses"].to_s.start_with?("actions/download-artifact@") && x.dig("with", "artifact-ids") == "${{ needs.build.outputs.ipa_artifact_id }}" }
    vstage = vtext.index { |t| t.include?("shasum -a 256 -c") && t.include?("verify-framework.sh") && t.include?('MEOW_TAILNET_REFERENCE=$reference" >> "$GITHUB_ENV"') }
    vcheck = vtext.index { |t| t.include?("verify-app-bundle.sh present") && t.include?('"$IPA_SHA256  $ipa" | shasum -a 256 -c -') }
    # The IPA's export compliance keys (absent, or YES with Apple's code, never NO): a step of its own
    # after the IPA is verified, with exactly this command and nothing that could skip, ignore or
    # reshape it (no if, continue-on-error, shell, env or working-directory).
    ec_command = 'python3 scripts/ci/export_compliance.py ipa "$RUNNER_TEMP/ipa/OpenSidecariOS.ipa"'
    ec = vsteps.index { |x| x["name"] == "Check the IPA's export compliance keys" }
    unless ec && vcheck && ec > vcheck && vsteps[ec].keys.sort == %w[name run] && run_text(vsteps[ec]).strip == ec_command
      err(name, "verify-ipa must check the IPA's export compliance keys in a step of its own after verifying the IPA, " \
                "running exactly: #{ec_command}")
    end
    unless (needs(verify_ipa) & %w[build tailnet-framework]).size == 2 && by_id && vstage && vcheck && by_id < vcheck && vstage < vcheck &&
           vsteps[vcheck].dig("env", "IPA_SHA256") == "${{ needs.build.outputs.ipa_sha256 }}"
      err(name, "verify-ipa must take the IPA by artifact id, stage its own MeowTailnet reference by digest, then verify the IPA")
    end
    # What later jobs and the release state take from verify-ipa is what its check step wrote, after
    # checking it: the digest, and the app, version and build read from the IPA (review R-017 Medium 4).
    vid = vcheck && vsteps[vcheck]["id"]
    vt = vcheck ? vtext[vcheck] : ""
    out_at = vt.index('{ echo "ipa_sha256=$IPA_SHA256"; echo "build=$BUILD"; } >> "$GITHUB_OUTPUT"')
    unless vid && %w[ipa_sha256 build].all? { |o| verify_ipa.dig("outputs", o) == "${{ steps.#{vid}.outputs.#{o} }}" } && out_at &&
           [vt.index("verify-app-bundle.sh present"), vt.index("verify-app-bundle.sh absent"), vt.index("CFBundleVersion")].all? { |i| i && i < out_at } &&
           vt.include?("CFBundleIdentifier)\" == com.raisecaterror.meowdisplay.ios") && vt.include?('CFBundleShortVersionString)" == "$VERSION"') &&
           vsteps[vcheck].dig("env", "VERSION") == "${{ inputs.version }}" && vsteps[vcheck].dig("env", "BUILD") == "${{ needs.number.outputs.build }}"
      err(name, "verify-ipa's outputs must be written by its check step after it verified the IPA, its bundle id, version and build")
    end
    [verify_ipa, upload].each_with_index do |j, n|
      ok = steps(j).any? { |x| x.dig("env", "IPA_ARTIFACT_ID") == "${{ needs.build.outputs.ipa_artifact_id }}" && run_text(x).include?('[[ "$IPA_ARTIFACT_ID" =~ ^[1-9][0-9]*$ ]]') && unconditional?(x) }
      err(name, "#{%w[verify-ipa upload][n]} must refuse an empty or non-numeric IPA artifact id before downloading") unless ok
    end
    require_unconditional(name, "verify-ipa", vsteps[vstage], "staging the MeowTailnet reference") if vstage
    require_unconditional(name, "verify-ipa", vsteps[vcheck], "verifying the IPA") if vcheck
    # upload: the verified bytes only.
    usteps = steps(upload)
    utext = usteps.map { |x| run_text(x) }
    uby_id = usteps.index { |x| x["uses"].to_s.start_with?("actions/download-artifact@") && x.dig("with", "artifact-ids") == "${{ needs.build.outputs.ipa_artifact_id }}" }
    ucheck = utext.index { |t| t.include?("shasum -a 256 -c -") }
    ugo = utext.index { |t| t.include?("bundle exec fastlane ios upload_verified_ipa") }
    unless needs(upload).include?("verify-ipa") && uby_id && ucheck && ugo && uby_id < ucheck && ucheck <= ugo &&
           usteps[ucheck].dig("env", "IPA_SHA256") == "${{ needs.verify-ipa.outputs.ipa_sha256 }}" &&
           (at = utext[ugo].index("shasum -a 256 -c -")) && at < utext[ugo].index("upload_verified_ipa") &&
           usteps[ugo].dig("env", "IPA_SHA256") == "${{ needs.verify-ipa.outputs.ipa_sha256 }}"
      err(name, "upload must check the IPA against verify-ipa's digest before uploading it")
    end
    require_unconditional(name, "upload", usteps[ucheck], "checking the IPA's digest") if ucheck
    err(name, "upload must not build or sign") if utext.join("\n").match?(/build_candidate|build_app|\bmatch\b|xcodebuild/) || upload.to_s.include?("MATCH_")
    err(name, "only upload may upload the IPA") if jobs.any? { |id, j| id != "upload" && steps(j).any? { |x| run_text(x).include?("upload_verified_ipa") } }
    rec = steps(jobs["record"] || {}).find { |x| run_text(x).include?("state record STATE --platform ios --stage \"$stage\"") }
    unless rec && rec.dig("env", "BUILD") == "${{ needs.verify-ipa.outputs.build }}" && rec.dig("env", "IPA_SHA256") == "${{ needs.verify-ipa.outputs.ipa_sha256 }}"
      err(name, "record must record the build and digest verify-ipa read from the IPA")
    end
  end
end

# MARK: - Verified artifacts are written once

# The artifacts later jobs and publication hold others to: one job uploads each, and none may be
# overwritten (a run keeps one artifact per name, so a second upload of it fails).
BOUND_ARTIFACTS = { "mac-verified-dmgs" => ["release-mac.yml", "verify-artifacts"], "ios-ipa" => ["release-ios.yml", "build"] }.freeze
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next unless (doc = load(name))

  doc.fetch("jobs", {}).each do |id, job|
    steps(job).each do |s|
      next unless s["uses"].to_s.start_with?("actions/upload-artifact@")

      err(name, "job #{id}: no artifact upload may overwrite another") if s.fetch("with", {}).key?("overwrite")
      artifact = s.dig("with", "name").to_s
      owner = BOUND_ARTIFACTS[artifact]
      err(name, "job #{id} uploads #{artifact}, which only #{owner.join(' ')} may") if owner && owner != [name, id]
      # A bound artifact's upload must happen, or the run must fail (review R-017 Medium 3).
      if owner && (s.key?("if") || s.key?("continue-on-error"))
        err(name, "job #{id}: the #{artifact} upload must run unconditionally (no if or continue-on-error)")
      end
      # A name computed at run time could be a bound one: its literal prefix must rule that out.
      if artifact.include?("${{")
        prefix = artifact[0...artifact.index("${{")]
        if prefix.empty? || BOUND_ARTIFACTS.keys.any? { |b| b.start_with?(prefix) || prefix.start_with?(b) }
          err(name, "job #{id}: artifact name #{artifact.inspect} needs a literal prefix no verified artifact's name shares")
        end
      end
    end
  end
end

# The MeowTailnet identity check may be skipped only where the DMGs are first proven byte-identical
# to the ones the candidate's verify-artifacts checked, by the digests that job wrote.
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next unless (doc = load(name))

  doc.fetch("jobs", {}).each do |id, job|
    steps(job).each do |s|
      text = run_text(s)
      at = [text.index("MEOW_TAILNET_CHECKED_BY_DIGEST"), (s["env"] || {}).key?("MEOW_TAILNET_CHECKED_BY_DIGEST") ? 0 : nil].compact.min
      next unless at

      # The digests are the candidate's verify-artifacts' own (mac-verified-dmgs, from that run), not
      # the release state's.
      digest = text.index("shasum -a 256 --strict -c verified/verified-dmgs.sha256")
      fetched = steps(job).any? do |x|
        x["uses"].to_s.start_with?("actions/download-artifact@") && x["with"].is_a?(Hash) &&
          x["with"]["name"] == "mac-verified-dmgs" && x["with"]["path"] == "verified" &&
          x["with"]["run-id"] == "${{ steps.candidate.outputs.run_id }}" && !x.key?("if")
      end
      next if name == "release-publish.yml" && fetched && digest && digest < at && !(s["env"] || {}).key?("MEOW_TAILNET_CHECKED_BY_DIGEST")

      err(name, "job #{id} skips the MeowTailnet identity check without first proving the DMGs are the verified candidate's")
    end
  end
end

# Set in job- or workflow-level env, the skip would cover steps the proof above does not precede.
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next unless (doc = load(name))

  err(name, "MEOW_TAILNET_CHECKED_BY_DIGEST may not be set in workflow-level env") if (doc["env"] || {}).to_s.include?("MEOW_TAILNET_CHECKED_BY_DIGEST")
  doc.fetch("jobs", {}).each do |id, job|
    err(name, "job #{id}: MEOW_TAILNET_CHECKED_BY_DIGEST may not be set in job-level env") if job.is_a?(Hash) && (job["env"] || {}).to_s.include?("MEOW_TAILNET_CHECKED_BY_DIGEST")
  end
end

# MARK: - Publication

if (doc = load("release-publish.yml"))
  name = "release-publish.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-stores website-update release-pr release-publish release-state])
  jobs = doc["jobs"]
  guard = jobs["guard"]
  if guard.nil?
    err(name, "missing the guard job")
  else
    err(name, "guard must reject any ref but release/<version>") unless release_ref_guard?(steps(guard).first || {}, version_from_input: true)
    err(name, "guard must require the branch to be at the candidate commit") unless run_text(steps(guard).first || {}).include?('"$GITHUB_SHA" = "$SHA"')
    # Every Tests job, the complete iPhone Duo UI suite included, passed on that exact commit.
    err(name, "guard must check that Tests passed on the candidate commit") unless steps(guard).any? { |s|
      run_text(s).include?('scripts/ci/promotion_gate.py verify "$SHA" "release/$VERSION"')
    } && guard.dig("permissions", "actions") == "read"
  end
  jobs.each do |id, job|
    next if id == "guard"

    err(name, "job #{id} must depend on guard") unless transitive_needs(jobs, id).include?("guard")
    next unless steps(job).any? { |s| run_text(s).match?(PUBLISHING) }

    err(name, "only publish-mac may touch tags, releases or assets (#{id} does)") unless id == "publish-mac"
  end
  pm = jobs["publish-mac"]
  if pm.nil?
    err(name, "missing the publish-mac job")
  else
    s = steps(pm)
    err(name, "publish-mac must use the release-publish environment") unless env_name(pm) == "release-publish"
    # Its only secret is the release App key, for the release-state token:
    # contents-only, the same power publish-mac's GITHUB_TOKEN already has.
    s.each do |x|
      next unless uses_secrets?(x)
      next if x["id"] == "state-token" && x.to_s.scan(/secrets\.(\w+)/).flatten.uniq == ["RELEASE_APP_PRIVATE_KEY"]

      err(name, "publish-mac must not use secrets other than the release App key for the release-state token")
    end
    check = s.index { |x| run_text(x).include?("check-environment.sh release-publish --require-reviewers") }
    gate = s.index { |x| run_text(x).include?("publish start STATE") }
    first_publish = s.index { |x| run_text(x).match?(PUBLISHING) }
    draft = s.index { |x| run_text(x).match?(/gh release create\b.*--draft/m) }
    verify = s.index { |x| run_text(x).include?("gh release download") && run_text(x).include?("shasum -a 256 -c") }
    live = s.index { |x| run_text(x).include?("--draft=false") }
    revert = s.index { |x| run_text(x).include?("--latest") && run_text(x).include?("--draft=true") }
    auto = s.find { |x| run_text(x).include?("check-environment.sh release-publish") }
    unless auto && run_text(auto).include?("auto-publish-after-approval") && run_text(auto).include?("AUTO_SWITCH")
      err(name, "publish-mac may skip the reviewer check only when both auto-publish switches are set")
    end
    err(name, "publish-mac must check release-publish's reviewers before the gate") unless check && gate && check < gate
    err(name, "publish-mac must open the gate (publish start) before publishing") unless gate && first_publish && gate < first_publish
    err(name, "publish-mac must create the release as a draft first") unless draft && draft == first_publish
    err(name, "publish-mac must verify the draft's assets before Latest") unless draft && verify && live && draft < verify && verify < live
    err(name, "publish-mac must sort expected draft asset names with LC_ALL=C sort") unless s.any? { |x| run_text(x).include?("LC_ALL=C sort") }
    err(name, "publish-mac must revert Latest when the live feeds don't verify") unless live && revert && live < revert
  end
  # The release state is written by GitHub Actions and is not evidence by
  # itself: approvals are re-observed in the stores before the Mac step, and
  # the Mac artifacts' run and contents are verified again.
  vs = jobs["verify-stores"]
  if vs.nil? || !needs(pm || {}).include?("verify-stores")
    err(name, "publish-mac must wait for verify-stores (live store approvals)")
  else
    vtext = steps(vs).map { |x| run_text(x) }.join("\n")
    unless vtext.include?("monitor STATE") && vtext.include?("--stores live") && vtext.include?("gate STATE")
      err(name, "verify-stores must observe the stores live and then pass the gate")
    end
  end
  if pm
    ptext = steps(pm).map { |x| run_text(x) }
    prov = ptext.index { |t| t.include?("actions/runs/$run_id") && t.include?(".github/workflows/release-candidate.yml $SHA release/$VERSION push") }
    reverify = ptext.index { |t| t.include?("verify-mac-artifact.sh") && t.include?("verify-feed.sh") }
    draft_idx = steps(pm).index { |x| run_text(x).match?(/gh release create\b.*--draft/m) }
    err(name, "publish-mac must check the candidate run's provenance before using its artifacts") unless prov
    err(name, "publish-mac must verify the DMGs and feeds again before the draft") unless reverify && draft_idx && reverify < draft_idx
  end
  stores = jobs["stores"]
  unless stores && needs(stores).include?("publish-mac") && stores["if"].to_s.include?("needs.publish-mac.result == 'success'")
    err(name, "stores must wait for publish-mac (or a resume)")
  end
end

# MARK: - Mac release recovery

if (doc = load("recover-mac-release.yml"))
  name = "recover-mac-release.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-publish website-update])
  jobs = doc["jobs"] || {}
  ver = jobs["verify"]
  # The site-evidence job only reads the private website repository.
  if (se = jobs["site-evidence"])
    tok = steps(se).find { |s| s["uses"].to_s.start_with?("actions/create-github-app-token@") } || {}
    perms = (tok["with"] || {}).select { |k, _| k.start_with?("permission-") }
    unless env_name(se) == "website-update" && perms == { "permission-contents" => "read" } &&
           se["permissions"] == { "contents" => "read" } && !se.to_s.include?("RELEASE_STATE_TOKEN")
      err(name, "site-evidence must stay read-only: website-update, website App token with contents: read only, no state token")
    end
  end
  err(name, "verify must preflight candidate configuration") unless ver && steps(ver).any? { |s| run_text(s).include?("reconcile-mac-release.sh --preflight") }
  pub = jobs["publish"]
  if pub.nil?
    err(name, "missing the publish job")
  else
    err(name, "publish job must use the release-publish environment") unless env_name(pub) == "release-publish"
    err(name, "publish job must depend on verify") unless needs(pub).include?("verify")
    err(name, "publish job must check release-publish with required reviewers") unless steps(pub).any? { |s| run_text(s).include?("check-environment.sh release-publish --require-reviewers") }
    # Only action=publish may edit the GitHub Release; reconcile and finish
    # write release-state only, with the release App's token.
    steps(pub).each do |s|
      text = run_text(s)
      if text.include?("recover-mac-release.sh --publish") && s["if"].to_s.gsub(/\s+/, " ") != "${{ inputs.action == 'publish' }}"
        err(name, "the publish step must run only for action == 'publish'")
      end
      if text.match?(/reconcile-mac-release\.sh --(execute|finish)/) &&
         s.dig("env", "RELEASE_STATE_TOKEN") != "${{ steps.state-token.outputs.token }}"
        err(name, "step #{s['name'].inspect} writes the release state without RELEASE_STATE_TOKEN")
      end
    end
  end
  # The unprotected verify job stays read-only: no environment, secret,
  # App token or write permission.
  if ver && (env_name(ver) || uses_secrets?(ver) || ver.to_s.include?("create-github-app-token") ||
             ver["permissions"] != { "contents" => "read" })
    err(name, "verify job must hold no credential: no environment, secret, App token or write permission")
  end
end

# MARK: - Finish a release's website step

if (doc = load("finish-release-website.yml"))
  name = "finish-release-website.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-publish website-update])
  no_publishing(name, doc)
  jobs = doc["jobs"] || {}
  jobs.each do |id, job|
    err(name, "job #{id}: its first step must reject any ref but release/X.Y.Z") unless release_ref_guard?(steps(job).first || {}, version_from_input: false)
  end
  # The site-evidence job only reads the private website repository.
  if (se = jobs["site-evidence"])
    tok = steps(se).find { |s| s["uses"].to_s.start_with?("actions/create-github-app-token@") } || {}
    perms = (tok["with"] || {}).select { |k, _| k.start_with?("permission-") }
    unless env_name(se) == "website-update" && perms == { "permission-contents" => "read" } &&
           se["permissions"] == { "contents" => "read" } && !se.to_s.include?("RELEASE_STATE_TOKEN")
      err(name, "site-evidence must stay read-only: website-update, website App token with contents: read only, no state token")
    end
  else
    err(name, "missing the site-evidence job")
  end
  fin = jobs["finish"]
  if fin.nil?
    err(name, "missing the finish job")
  else
    err(name, "finish must use the release-publish environment") unless env_name(fin) == "release-publish"
    err(name, "finish must wait for site-evidence") unless needs(fin).include?("site-evidence")
    err(name, "finish must check release-publish with required reviewers") unless steps(fin).any? { |s| run_text(s).include?("check-environment.sh release-publish --require-reviewers") }
    steps(fin).each do |s|
      next unless run_text(s).include?("finish-release-website.sh --finish")

      err(name, "the finish step must pass RELEASE_STATE_TOKEN from the release App token") unless s.dig("env", "RELEASE_STATE_TOKEN") == "${{ steps.state-token.outputs.token }}"
    end
  end
end

# MARK: - Release PR, dry run, monitor

if (doc = load("release-pr.yml"))
  name = "release-pr.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-pr])
  no_publishing(name, doc)
  rp = doc["jobs"].values.flat_map { |j| steps(j) }.select { |s| s["uses"].to_s.start_with?("googleapis/release-please-action@") }
  err(name, "must run release-please exactly once") unless rp.size == 1
  rp.each do |s|
    w = s["with"] || {}
    err(name, "release-please must set skip-github-release: true") unless w["skip-github-release"] == true
    err(name, "release-please must target the release branch it runs on") unless w["target-branch"] == "${{ github.ref_name }}"
    err(name, "release-please must use the App token, not GITHUB_TOKEN") unless w["token"].to_s.include?("steps.app-token.outputs.token")
  end
  job = doc["jobs"].values.first || {}
  err(name, "its first step must reject any ref but release/X.Y.Z") unless release_ref_guard?(steps(job).first || {}, version_from_input: false)
end

if (doc = load("release-dry-run.yml"))
  name = "release-dry-run.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-build release-pr ios-upload android-upload release-stores website-update
                                              release-state])
  no_publishing(name, doc)
  rs = doc.dig("jobs", "release-state")
  unless rs && env_name(rs) == "release-state" && steps(rs).any? { |s| run_text(s).include?("check-release-state-access.sh") }
    err(name, "must prove in a release-state job that only the release App writes release-state")
  end
  # Signing needs the private key, not just the certificate: import match into a
  # throwaway keychain and require a valid Developer ID identity there.
  rb = doc.dig("jobs", "release-build")
  unless rb && env_name(rb) == "release-build" &&
         steps(rb).any? { |s| run_text(s).strip == "scripts/release/check-developer-id-identity.sh" }
    err(name, "must prove in a release-build job that the Developer ID identity in match imports with its private key")
  end
  # The website App: minted as release-publish.yml mints it, then used read-only.
  wu = doc.dig("jobs", "website-update")
  site = wu && steps(wu).find { |s| s["id"] == "site-token" }
  unless wu && env_name(wu) == "website-update" && steps(wu).any? { |s| run_text(s).include?("check-website-app-access.sh") } &&
         site && site["uses"].to_s.start_with?("actions/create-github-app-token@") &&
         site["with"] == { "client-id" => "${{ vars.WEBSITE_APP_CLIENT_ID }}",
                           "private-key" => "${{ secrets.WEBSITE_APP_PRIVATE_KEY }}",
                           "owner" => "raiseCatError", "repositories" => "MeowDisplayWebsite",
                           "permission-contents" => "write", "permission-pull-requests" => "write" }
    err(name, "must prove in a website-update job that the website App's publish token can be minted (check-website-app-access.sh)")
  end
  if doc.to_s.include?("update-website.sh")
    err(name, "must not run update-website.sh: the dry run never publishes to the website")
  end
end

# The access check runs one job, from the default branch, in its own environment, whose
# only secret is the release App key; it writes nothing but the access check's record.
if (doc = load("release-state-access.yml"))
  name = "release-state-access.yml"
  common(name, doc)
  only_trigger(name, doc, "workflow_dispatch")
  secrets_behind_environments(name, doc, %w[release-state-check])
  no_publishing(name, doc)
  jobs = doc.fetch("jobs", {})
  job = jobs.values.first || {}
  err(name, "must have exactly one job") unless jobs.length == 1
  err(name, "its job must use the release-state-check environment") unless env_name(job) == "release-state-check"
  first = run_text(steps(job).first || {})
  unless first.include?("exit 1") && first.include?('"refs/heads/$DEFAULT_BRANCH"')
    err(name, "its first step must reject any ref but the default branch")
  end
  unless steps(job).any? { |s| run_text(s).include?("check-environment.sh release-state-check --branches main") }
    err(name, "must check that release-state-check allows main only")
  end
  unless job.to_s.scan(/secrets\.(\w+)/).flatten.uniq == ["RELEASE_APP_PRIVATE_KEY"]
    err(name, "its only secret is the release App key")
  end
  runs = steps(job).map { |s| run_text(s) }.reject(&:empty?)
  unless runs.any? { |t| t.include?("check-release-state-access.sh") } &&
         runs.none? { |t| t.match?(/release-state\.sh|meow-release|fastlane|xcodebuild|gradle/) }
    err(name, "must only run check-release-state-access.sh")
  end
end

# Only release workflows may write the release state.
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next if RELEASE_WORKFLOWS.include?(name)

  err(name, "only release workflows may touch the release state") if File.read(path).match?(/release-state\.sh|refs\/heads\/release-state/)
end

if (doc = load("release-monitor.yml"))
  common("release-monitor.yml", doc)
  secrets_behind_environments("release-monitor.yml", doc, %w[release-stores])
  doc["jobs"].each do |id, job|
    steps(job).each do |s|
      err("release-monitor.yml", "job #{id} publishes; the monitor only dispatches release-publish.yml") if run_text(s).match?(PUBLISHING)
    end
  end
  # The pre-check that spares an approval when nothing is in flight holds no credential.
  pending = doc.dig("jobs", "pending")
  if pending.nil? || env_name(pending) || uses_secrets?(pending) || pending["permissions"] != { "contents" => "read" } ||
     pending.to_s.include?("create-github-app-token") || pending.to_s.include?("RELEASE_STATE_TOKEN")
    err("release-monitor.yml", "its pending job must be read-only: no environment, secret, App token or write permission")
  end
  monitor = doc.dig("jobs", "monitor") || {}
  unless needs(monitor).include?("pending") && monitor["if"].to_s.include?("needs.pending.outputs.versions != ''")
    err("release-monitor.yml", "the monitor job must run only when the pending job found an unfinished release")
  end
  # An App Review submission authorized per run comes only from a person's
  # dispatch input, never from a scheduled run.
  steps(monitor).each do |s|
    value = s.dig("env", "IOS_SUBMISSION_AUTHORIZED")
    next if value.nil?

    unless value.to_s.include?("github.event_name == 'workflow_dispatch' && inputs.submit_ios")
      err("release-monitor.yml", "IOS_SUBMISSION_AUTHORIZED may come only from a dispatched run's submit_ios input")
    end
  end
end

# The dry run doesn't check credentials of a platform the release excludes.
if (doc = load("release-dry-run.yml"))
  android = doc.dig("jobs", "android-upload") || {}
  unless needs(android).include?("platforms") && android["if"].to_s.strip == "needs.platforms.outputs.android == 'true'"
    err("release-dry-run.yml", "android-upload must be skipped when the release config excludes Android")
  end
end

# MARK: - The main-branch preflight holds no credential

# release-preflight.yml runs from the default branch, where no signing or store
# environment releases its secrets; it must stay that way: dispatch-only, no
# environment, no secret, no App token, read-only permissions.
if (doc = load("release-preflight.yml"))
  err("release-preflight.yml", "must be workflow_dispatch only") unless triggers(doc).keys == ["workflow_dispatch"]
  err("release-preflight.yml", "top-level permissions must be {}") unless doc["permissions"] == {}
  doc.fetch("jobs", {}).each do |id, job|
    if env_name(job) || uses_secrets?(job) || job.to_s.include?("create-github-app-token") ||
       job["permissions"] != { "contents" => "read" }
      err("release-preflight.yml", "job #{id} must hold no credential: no environment, secret, App token or write permission")
    end
  end
end

# MARK: - Release state is written only with the release App's token

# Only the release App may update the release-state branch (its ruleset), so
# every job that changes the state mints that App's token, limited to
# contents, and hands it to release-state.sh as RELEASE_STATE_TOKEN.
STATE_WRITE = /\b(init|candidate|record|monitor|publish [a-z-]+) STATE\b/
if (doc = load("release-candidate.yml"))
  secrets_behind_environments("release-candidate.yml", doc, %w[release-state])
end
RELEASE_WORKFLOWS.each do |name|
  next unless (doc = load(name))

  doc.fetch("jobs", {}).each do |id, job|
    writes = steps(job).select { |s| run_text(s).match?(STATE_WRITE) }
    next if writes.empty?

    token = steps(job).find { |s| s["id"] == "state-token" }
    unless token && token["uses"].to_s.start_with?("actions/create-github-app-token@") &&
           token.dig("with", "permission-contents") == "write" &&
           token.dig("with", "client-id") == "${{ vars.RELEASE_APP_CLIENT_ID }}" &&
           token.dig("with", "private-key") == "${{ secrets.RELEASE_APP_PRIVATE_KEY }}" &&
           (token["with"].keys - %w[client-id private-key permission-contents]).empty?
      err(name, "job #{id} writes the release state without the release App's contents-only token (state-token)")
      next
    end
    writes.each do |s|
      next if s.dig("env", "RELEASE_STATE_TOKEN") == "${{ steps.state-token.outputs.token }}"

      err(name, "job #{id}: step #{s['name'].inspect} writes the release state without RELEASE_STATE_TOKEN")
    end
  end
end

# MARK: - Tools in credentialed jobs come pinned

# A job bound to an environment holds signing, upload or publishing credentials: a tool it runs
# must be the reviewed bytes, not whatever a package manager serves that day (review R-009 High 3).
# XcodeGen comes from scripts/ci/install-xcodegen.sh (version and SHA-256 in xcodegen.env), in
# every workflow, so no job generates the project with another one.
MUTABLE_INSTALL = /\bbrew\s+(?:install|upgrade|reinstall|tap|bundle)\b|\b(?:pip3?|npm|gem|go)\s+install\b|\bnpx\s/
Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next unless (doc = load(name))

  doc.fetch("jobs", {}).each do |id, job|
    installed = false
    steps(job).each do |s|
      text = run_text(s)
      if env_name(job) && (m = text[MUTABLE_INSTALL])
        err(name, "job #{id} (environment #{env_name(job)}) installs from a mutable source (#{m.strip}); " \
                  "use a pinned, digest-checked tool")
      end
      if text.include?("scripts/ci/install-xcodegen.sh")
        require_unconditional(name, id, s, "the pinned XcodeGen installer")
      end
      text.each_line do |line|
        installed ||= line.include?("scripts/ci/install-xcodegen.sh") && unconditional?(s)
        next unless line.match?(/\bxcodegen\s/)

        if env_name(job)
          # PATH is whatever the runner image and earlier steps made it; a credentialed job runs the
          # executable the installer printed, in the same step.
          err(name, "job #{id} (environment #{env_name(job)}) runs xcodegen from PATH; run the path " \
                    "scripts/ci/install-xcodegen.sh prints (\"$xcodegen\" generate)")
        elsif !installed
          err(name, "job #{id} runs xcodegen without the pinned scripts/ci/install-xcodegen.sh")
        end
      end
    end
  end
end

# MARK: - Scheduled workflows stay off until enabled

Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  doc = YAML.safe_load(File.read(path), aliases: false)
  next unless triggers(doc).key?("schedule")

  switch = SCHEDULE_SWITCHES[name]
  unless switch
    err(name, "scheduled, but has no enabling repository variable")
    next
  end
  doc["jobs"].each do |id, job|
    condition = job["if"].to_s
    unless condition.include?("vars.#{switch} == 'enabled'") && condition.include?("workflow_dispatch")
      err(name, "job #{id} must run on schedule only while vars.#{switch} is enabled")
    end
  end
end

# MARK: - External reference

if (doc = load("reference-sync.yml"))
  name = "reference-sync.yml"
  common(name, doc)
  err(name, "must not use secrets") if uses_secrets?(doc)
  no_publishing(name, doc)
  err(name, "must not run on push or pull requests") if (triggers(doc).keys & %w[push pull_request pull_request_target]).any?
  text = doc["jobs"].values.flat_map { |j| steps(j) }.map { |s| run_text(s) }.join("\n")
  err(name, "must verify the external repository's pinned identity") unless text.include?("R_kgDOS2SYLQ peetzweg/opendisplay main")
  err(name, "must sync through scripts/reference/sync-reference.sh") unless text.include?("scripts/reference/sync-reference.sh")
end
if File.exist?(SYNC_SCRIPT)
  script = File.read(SYNC_SCRIPT)
  pushes = script.lines.grep(/\bpush\b/).map(&:strip).reject { |l| l.start_with?("#") }
  unless pushes.size == 1 && pushes.first.include?(':$target"') && !pushes.first.match?(/--force|\+refs|\s-f\b/)
    err("sync-reference.sh", "must push only reference/opendisplay, without force")
  end
  err("sync-reference.sh", "target must be refs/heads/reference/opendisplay") unless script.include?("target=refs/heads/reference/opendisplay")
  fetches = script.lines.grep(/\bfetch\b/).reject { |l| l.strip.start_with?("#") }
  err("sync-reference.sh", "every fetch must use --no-tags") unless fetches.all? { |l| l.include?("--no-tags") }
  err("sync-reference.sh", "must never merge, cherry-pick or rebase") if script.match?(/git_? (merge(?! *-base)|cherry-pick|rebase)/)
else
  err("sync-reference.sh", "missing")
end

if (doc = load("reference-intake.yml"))
  common("reference-intake.yml", doc)
  writes = doc["jobs"].values.any? { |j| j["permissions"].is_a?(Hash) && j["permissions"].values.include?("write") }
  err("reference-intake.yml", "must be read-only") if writes || uses_secrets?(doc)
end

# MARK: - Every other workflow

Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  next if RELEASE_WORKFLOWS.include?(name) || %w[reference-sync.yml reference-intake.yml].include?(name)

  doc = YAML.safe_load(File.read(path), aliases: false)
  common(name, doc, pin: false)
  no_publishing(name, doc)
  # Signing and store secrets live behind the release environments; a
  # workflow outside the release set (an inherited one included) gets none.
  err(name, "uses secrets; only release workflows may, behind their environments") if uses_secrets?(doc)
  err(name, "release-please runs only in release-pr.yml") if File.read(path).include?("googleapis/release-please-action")
end

# Resumed publication (the monitor dispatches resume: true): no path may
# release a store version without the final release-publish approval, and a
# resume re-derives every fact live instead of trusting the release state.
if (doc = load("release-publish.yml"))
  name = "release-publish.yml"
  jobs = doc["jobs"]
  ar = jobs["authorize-resume"]
  vr = jobs["verify-resume"]
  vs = jobs["verify-stores"]
  if ar.nil? || env_name(ar) != "release-publish" ||
     steps(ar).none? { |x| run_text(x).include?("check-environment.sh release-publish --require-reviewers") }
    err(name, "authorize-resume must hold the release-publish approval (required reviewers) for every resume")
  end
  if vr.nil? || !transitive_needs(jobs, "verify-resume").include?("authorize-resume")
    err(name, "verify-resume must run only after authorize-resume")
  else
    text = steps(vr).map { |x| run_text(x) }.join("\n")
    err(name, "verify-resume must confirm store approvals live (verify-live)") unless text.include?("verify-live STATE")
    err(name, "verify-resume must confirm the Mac release is Latest") unless text.include?("releases/latest")
    err(name, "verify-resume must check the live artifacts against the recorded hashes") unless text.include?("sha256sum -c")
    err(name, "verify-resume must find a successful publish-mac job for this commit") unless text.include?('select(.name == "publish-mac" and .conclusion == "success")')
  end
  if vs.nil? || steps(vs).none? { |x| run_text(x).include?("verify-live STATE") }
    err(name, "verify-stores must confirm store approvals live (verify-live), not only the recorded state")
  end
  jobs.each do |id, job|
    next unless steps(job).any? { |x| run_text(x).include?("publish stores STATE") }

    deps = transitive_needs(jobs, id)
    unless %w[publish-mac authorize-resume verify-resume].all? { |d| deps.include?(d) }
      err(name, "job #{id} releases store versions without depending on publish-mac, authorize-resume and verify-resume")
    end
    unless job["if"].to_s.include?("inputs.resume && needs.verify-resume.result == 'success'") &&
           job["if"].to_s.include?("!inputs.resume && needs.publish-mac.result == 'success'")
      err(name, "job #{id} must run only after publish-mac, or on resume only after verify-resume succeeded")
    end
  end
end

# MARK: - Executed scripts are executable in Git

# A workflow step that runs `scripts/...` directly needs the file's Git mode
# to be 100755: the runner's checkout restores modes from Git, so a 100644
# script fails there with "Permission denied" (2.1.0 recovery run 43117186436)
# while tests that run it through `bash` still pass. Shell scripts under
# scripts/ also call each other directly ("$here/release-state.sh"), so every
# tracked scripts/**/*.sh must be executable too. Git's index is the source of
# truth, not the local filesystem. MEOW_REPO_ROOT (tests only) points at another
# repository's index.
REPO_ROOT = ENV["MEOW_REPO_ROOT"] || File.expand_path("../..", __dir__)
# A script path in command position: line start, or after ; & | ( { $( ! or a
# shell keyword. `ruby scripts/x.rb`, `bash scripts/x.sh` and `. scripts/x.env`
# name their interpreter and need no executable bit.
DIRECT_SCRIPT = %r!(?:^|[;&|(\{]|\$\(|\!|\b(?:then|do|else|if|exec|time)\b)\s*(scripts/[A-Za-z0-9_./-]+)!.freeze

def git_modes(root)
  out = IO.popen(["git", "-C", root, "ls-files", "-s", "--", "scripts"], err: File::NULL, &:read)
  return nil unless $?.success?

  out.lines.to_h do |line|
    meta, path = line.chomp.split("\t", 2)
    [path, meta.split(" ").first]
  end
end

if (modes = git_modes(REPO_ROOT))
  Dir[File.join(DIR, "*.yml")].sort.each do |path|
    name = File.basename(path)
    doc = YAML.safe_load(File.read(path), aliases: false)
    doc.fetch("jobs", {}).each do |id, job|
      steps(job).each do |s|
        run_text(s).each_line do |line|
          next if line.strip.start_with?("#")

          line.scan(DIRECT_SCRIPT).flatten.uniq.each do |script|
            script = script.sub(/[.,]+\z/, "")
            mode = modes[script]
            if mode.nil?
              err(name, "job #{id} runs #{script}, which Git does not track")
            elsif mode != "100755"
              err(name, "job #{id} runs #{script} directly, but Git tracks it as #{mode}, not 100755 " \
                        "(git update-index --chmod=+x #{script})")
            end
          end
        end
      end
    end
  end
  modes.each do |script, mode|
    next unless script.end_with?(".sh") || script == "scripts/release/meow-release"
    next if mode == "100755"

    err(script, "tracked as #{mode}; scripts are executed directly and must be 100755 (git update-index --chmod=+x #{script})")
  end
else
  err(REPO_ROOT, "cannot read Git file modes (git ls-files); executable bits must be checked from Git")
end

# MARK: - Store uploads go through the reviewed fastlane lanes only

# fastlane/Fastfile is pinned to a reviewed version whose upload lanes never answer export compliance,
# wait for processing, distribute or submit (scripts/release/check-fastlane-uploads.rb). A workflow
# that ran pilot or deliver itself, or another upload tool, would go around it (third export
# compliance review, S1): every fastlane command in a workflow is one of these lanes, alone on its
# line, and nothing else names an upload tool.
FASTLANE_LANES = {
  "release-ios.yml" => ["ios next_build_number", "ios build_candidate", "ios upload_verified_ipa"],
  "release-mac.yml" => ['mac sign_app "app:$APP"', 'mac notarize_app "app:$APP"', 'mac package_dmg "app:$APP"']
}.freeze
# (The release tooling's own App Store Connect client, MeowRelease::AppStoreConnect, never sets export
# compliance: scripts/ci/test_export_compliance.py refuses that anywhere in scripts/release and .github.)
STORE_UPLOAD = /\b(pilot|deliver|altool|iTMSTransporter|upload_to_testflight|upload_to_app_store|testflight|appstore)\b|
                upload-testflight/xi
UPLOAD_ACTION = /#{STORE_UPLOAD}|app-store-connect|appstore-connect|fastlane/i

# fastlane reads the Fastfile, Appfile and Gemfile it finds from the working directory, and Bundler,
# Ruby and fastlane take settings from the environment: a job that runs a lane changes neither (fourth
# review, B1: a second fastlane/ folder plus a working-directory would run an unreviewed Fastfile).
REDIRECTS = /\b(BUNDLE_[A-Z_]+|FASTLANE_[A-Z_]+|RUBYOPT|RUBYLIB|GEM_HOME|GEM_PATH|PILOT_[A-Z_]+|DELIVER_[A-Z_]+)\b/
MOVES = /(\A|[;&|({]\s*|\bthen\s+|\bdo\s+)(cd|pushd|popd)\b/

Dir[File.join(DIR, "*.yml")].sort.each do |path|
  name = File.basename(path)
  doc = YAML.safe_load(File.read(path), aliases: false)
  lanes = FASTLANE_LANES.fetch(name, [])
  (doc["jobs"] || {}).each do |id, job|
    runs_lane = steps(job).any? { |step| run_text(step).match?(/\bfastlane\b/i) }
    if runs_lane
      if (m = doc["env"].to_h.keys.join(" ").match(REDIRECTS))
        err(name, "job #{id}: runs fastlane, so its workflow's environment must not set #{m[0]}")
      end
      if [job, doc].any? { |d| d.dig("defaults", "run").is_a?(Hash) && d.dig("defaults", "run").key?("working-directory") }
        err(name, "job #{id}: runs fastlane, so it and its workflow must not set a default working-directory")
      end
      if (m = job["env"].to_h.keys.join(" ").match(REDIRECTS))
        err(name, "job #{id}: runs fastlane, so its environment must not set #{m[0]}")
      end
      steps(job).each do |step|
        where = "job #{id}: runs fastlane, so step #{(step['name'] || step['uses']).inspect}"
        err(name, "#{where} must not set working-directory or shell") if step.key?("working-directory") || step.key?("shell")
        if (m = step["env"].to_h.keys.join(" ").match(REDIRECTS))
          err(name, "#{where} must not set #{m[0]}")
        end
        text = run_text(step)
        err(name, "#{where} must not change directory") if text.lines.any? { |l| l.strip.match?(MOVES) }
        # Not in its commands at all: before the fastlane command, exported, continued over lines or
        # written to GITHUB_ENV for later steps, however it is spelled (sixth review).
        # Bash drops a backslash-newline before it reads names, so a name split across lines counts.
        if (m = text.gsub("\\\n", "").match(REDIRECTS))
          err(name, "#{where} must not mention #{m[0]} (fastlane would read it)")
        end
      end
    end
    err(name, "job #{id}: uses #{job['uses']} (store uploads go through the reviewed fastlane lanes)") if job["uses"].to_s.match?(UPLOAD_ACTION)
    steps(job).each do |step|
      err(name, "job #{id}: uses #{step['uses']} (store uploads go through the reviewed fastlane lanes)") if step["uses"].to_s.match?(UPLOAD_ACTION)
      run_text(step).lines.map(&:strip).each do |line|
        if line.match?(/\bfastlane\b/i)
          command = line[/\A(?:[A-Z_][A-Z0-9_]*="?[^"\s]*"? )*bundle exec fastlane (.+)\z/, 1]
          unless command && lanes.include?(command)
            err(name, "job #{id}: runs fastlane other than its reviewed lanes (#{lanes.join(', ').then { |l| l.empty? ? 'none' : l }}): #{line}")
          end
        end
        err(name, "job #{id}: names a store upload tool outside the reviewed fastlane lanes: #{line}") if line.match?(STORE_UPLOAD)
      end
    end
  end
end

if @errors.empty?
  puts "release, store and repository workflows are fail-closed (#{DIR})"
else
  @errors.each { |e| puts "::error::#{e}" }
  exit 1
end
