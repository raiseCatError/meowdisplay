# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "tmpdir"
require "fileutils"
require "json"

# finish-release-website.sh as the workflow runs it: the script executed directly, the real
# release-state.sh -> meow-release state machine, and real git against local remotes seeded with a
# candidate commit and the actual 2.2.0 record (publication in progress, website failed after the
# runner's HTTP 403). Only the GitHub REST API (gh) and the website fetch (curl) are stubbed.
class FinishReleaseWebsiteTest < Minitest::Test
  ROOT = File.expand_path("../../..", __dir__)
  RELEASE_DIR = File.join(ROOT, "scripts/release")
  FIXTURE = File.join(__dir__, "fixtures/release-state-2.2.0-website-failed.json")
  GIT_ID = ["-c", "user.name=test", "-c", "user.email=test@example.invalid"].freeze
  SITE = "raiseCatError/MeowDisplayWebsite"
  SITE_HEAD = "38426be3e61f4592cd2e3c313b606ea54f72c930"
  PROD = "https://meowdisplay.app"
  CHALLENGE = "HTTP/2 403\r\ncf-mitigated: challenge\r\nserver: cloudflare\r\n\r\n"

  def record
    @record ||= JSON.parse(File.read(FIXTURE))
  end

  def test_the_script_is_tracked_executable
    out, status = Open3.capture2("git", "-C", ROOT, "ls-files", "-s", "--", "scripts/release/finish-release-website.sh")
    assert status.success?
    assert_equal "100755", out.split(" ").first, "git update-index --chmod=+x scripts/release/finish-release-website.sh"
  end

  # A remote with the release-state branch and release/2.2.0 holding the release configuration.
  def setup_remotes(dir, mutate: nil)
    origin = File.join(dir, "origin.git")
    system("git", "init", "-q", "--bare", origin, exception: true)
    seed = File.join(dir, "seed")
    system("git", "init", "-q", seed, exception: true)
    FileUtils.mkdir_p(File.join(seed, ".github"))
    FileUtils.cp(File.join(ROOT, ".github/release-config.json"), File.join(seed, ".github/release-config.json"))
    system("git", "-C", seed, "add", "-A", exception: true)
    system("git", "-C", seed, *GIT_ID, "commit", "-q", "-m", "candidate", exception: true)
    @candidate = `git -C #{seed} rev-parse HEAD`.strip
    system("git", "-C", seed, "push", "-q", origin, "HEAD:refs/heads/release/2.2.0", exception: true)
    system("git", "-C", seed, "checkout", "-q", "--orphan", "release-state", exception: true)
    system("git", "-C", seed, "rm", "-rfq", ".", exception: true)
    FileUtils.mkdir_p(File.join(seed, "releases"))
    real = record["candidate"]["sha"]
    text = File.read(FIXTURE).gsub(real, @candidate)
    text = mutate.call(JSON.parse(text)) if mutate
    File.write(File.join(seed, "releases/2.2.0.json"), text)
    system("git", "-C", seed, "add", "-A", exception: true)
    system("git", "-C", seed, *GIT_ID, "commit", "-q", "-m", "seed", exception: true)
    system("git", "-C", seed, "push", "-q", origin, "HEAD:refs/heads/release-state", exception: true)
    work = File.join(dir, "work")
    system("git", "clone", "-q", "--no-checkout", "--no-tags", "file://#{origin}", work, exception: true)
    FileUtils.mkdir_p(File.join(work, "scripts"))
    FileUtils.cp_r(RELEASE_DIR, File.join(work, "scripts"), preserve: true)
    [origin, work]
  end

  def stub_bin(dir, release_json:, latest: "v2.2.0")
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(File.join(bin, "site/files"))
    File.write(File.join(bin, "release.json.mock"), release_json)
    File.write(File.join(bin, "gh"), <<~SH)
      #!/usr/bin/env bash
      case "$*" in
        "api repos/raiseCatError/meowdisplay/releases/tags/v2.2.0") cat "#{bin}/release.json.mock" ;;
        "api repos/raiseCatError/meowdisplay/releases/latest --jq .tag_name") echo "#{latest}" ;;
        "api repos/raiseCatError/meowdisplay/commits/v2.2.0 --jq .sha") echo "#{@candidate}" ;;
        "api repos/#{SITE}/commits/main --jq .sha") cat "#{bin}/site/head" ;;
        "api -H Accept: application/vnd.github.raw repos/#{SITE}/contents/"*)
          path=${4#repos/#{SITE}/contents/}; path=${path%%[?]ref=*}
          [ "${4##*[?]ref=}" = "$(cat "#{bin}/site/head")" ] || exit 1
          cat "#{bin}/site/files/$path" ;;
        *) echo "unexpected gh $*" >&2; exit 1 ;;
      esac
    SH
    File.write(File.join(bin, "curl"), <<~SH)
      #!/usr/bin/env bash
      hdr= out= fmt= url=
      while [ $# -gt 0 ]; do
        case "$1" in
          -D) hdr=$2; shift ;; -o) out=$2; shift ;; -w) fmt=$2; shift ;; --max-time) shift ;;
          -*) ;; *) url=$1 ;;
        esac
        shift
      done
      key=$(printf '%s' "${url%%[?]*}" | tr -c 'A-Za-z0-9._-' '_')
      d="#{bin}/www/$key"
      code=$(cat "$d/code" 2>/dev/null || echo 404)
      [ -z "$hdr" ] || cat "$d/headers" > "$hdr" 2>/dev/null || : > "$hdr"
      if [ -n "$out" ]; then cat "$d/body" > "$out" 2>/dev/null || : > "$out"; else cat "$d/body" 2>/dev/null; fi
      [ -z "$fmt" ] || printf '%s' "$code"
      exit 0
    SH
    FileUtils.chmod(0o755, [File.join(bin, "gh"), File.join(bin, "curl")])
    bin
  end

  def web(bin, url, body, code: 200, headers: "HTTP/2 #{code}\r\n\r\n")
    d = File.join(bin, "www", url.gsub(/[^A-Za-z0-9._-]/, "_"))
    FileUtils.mkdir_p(d)
    File.write(File.join(d, "code"), code.to_s)
    File.write(File.join(d, "headers"), headers)
    File.write(File.join(d, "body"), body)
  end

  def site(bin, manifest, prod_llms: "llms 2.2\n", prod_manifest: :challenge)
    File.write(File.join(bin, "site/head"), "#{SITE_HEAD}\n")
    files = { "release.json" => manifest, "llms.txt" => "llms 2.2\n", "site.js" => "/* site 2.2 */\n" }
    files.each { |name, body| File.write(File.join(bin, "site/files", name), body) }
    web(bin, "#{PROD}/llms.txt", prod_llms)
    web(bin, "#{PROD}/site.js", files["site.js"])
    case prod_manifest
    when :challenge then web(bin, "#{PROD}/release.json", "<title>Just a moment...</title>", code: 403, headers: CHALLENGE)
    when :forbidden then web(bin, "#{PROD}/release.json", "forbidden", code: 403)
    else web(bin, "#{PROD}/release.json", prod_manifest)
    end
  end

  def release(draft: false, tamper: nil)
    assets = record.dig("platforms", "mac", "artifacts").map { |a| [a["name"], a["sha256"]] }
    assets << ["SHA256SUMS.txt", "f" * 64]
    assets.map! { |n, h| [n, n == tamper ? "0" * 64 : h] }
    { "tag_name" => "v2.2.0", "draft" => draft,
      "assets" => assets.map { |n, h| { "name" => n, "digest" => "sha256:#{h}" } } }.to_json
  end

  def run_script(work, bin, origin, mode, extra = {}, *args)
    env = { "PATH" => "#{bin}:#{ENV['PATH']}", "RUNNER_TEMP" => File.dirname(bin), "GH_TOKEN" => "read-token",
            "RELEASE_STATE_TOKEN" => "app-token", "RELEASE_STATE_REMOTE" => "file://#{origin}",
            "GITHUB_REPOSITORY" => "raiseCatError/meowdisplay", "VERSION" => "2.2.0" }
    Open3.capture3(env.merge(extra), File.join(work, "scripts/release/finish-release-website.sh"), mode, *args)
  end

  def remote_state(origin)
    JSON.parse(`git -C #{origin} show refs/heads/release-state:releases/2.2.0.json`)
  end

  def state_commits(origin)
    `git -C #{origin} rev-list --count refs/heads/release-state`.to_i
  end

  # The manifest the record generates, the way the script compares it (from a scratch copy of the record).
  def generated_manifest(_work, _bin, origin, dir)
    cfg = File.join(dir, "cfg.json")
    File.write(cfg, `git -C #{origin} show #{@candidate}:.github/release-config.json`)
    state = File.join(dir, "scratch-record.json")
    File.write(state, `git -C #{origin} show refs/heads/release-state:releases/2.2.0.json`)
    out = File.join(dir, "manifest.json")
    _, err, status = Open3.capture3(File.join(RELEASE_DIR, "meow-release"), "publish", "website-manifest", state,
                                    "--config", cfg, "--out", out)
    assert status.success?, err
    File.read(out)
  end

  def scenario(release_json: release, latest: "v2.2.0", mutate: nil, **site_opts)
    Dir.mktmpdir do |dir|
      origin, work = setup_remotes(dir, mutate: mutate)
      bin = stub_bin(dir, release_json: release_json, latest: latest)
      manifest = generated_manifest(work, bin, origin, dir)
      site(bin, manifest, **site_opts)
      yield dir, origin, work, bin, manifest
    end
  end

  def evidence(work, bin, origin, dir)
    out = File.join(dir, "site-evidence")
    o, e, s = run_script(work, bin, origin, "--site-evidence", { "RELEASE_STATE_TOKEN" => "" }, out)
    assert s.success?, "#{o}\n#{e}"
    out
  end

  def test_after_a_cloudflare_challenge_verified_evidence_finishes_the_publication
    scenario do |dir, origin, work, bin, manifest|
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      assert status.success?, "#{out}\n#{err}"
      assert_equal "published", remote_state(origin).dig("publication", "stage")
      assert_equal "published", remote_state(origin).dig("website", "stage")
      assert_equal "https://meowdisplay.app/release.json", remote_state(origin).dig("website", "url")
      assert_empty remote_state(origin).dig("website", "blockers").to_a
    end
  end

  def test_a_direct_read_needs_no_evidence
    scenario(prod_manifest: nil) do |dir, origin, work, bin, manifest|
      web(bin, "#{PROD}/release.json", manifest)
      out, err, status = run_script(work, bin, origin, "--finish")
      assert status.success?, "#{out}\n#{err}"
      assert_equal "published", remote_state(origin).dig("publication", "stage")
    end
  end

  def refuse(origin, status, out, err, message)
    before = @before
    refute status.success?, "should have refused: #{out}"
    assert_match message, "#{out}\n#{err}"
    assert_equal before, state_commits(origin), "nothing may be recorded"
    assert_equal "in-progress", remote_state(origin).dig("publication", "stage")
  end

  def test_a_challenge_without_the_approvers_own_fetch_records_nothing
    scenario do |dir, origin, work, bin, _m|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish", { "SITE_EVIDENCE_DIR" => ev })
      refuse(origin, status, out, err, /live_release_sha256 is required/)
    end
  end

  def test_a_wrong_approver_hash_records_nothing
    scenario do |dir, origin, work, bin, _m|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish", { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => "a" * 64 })
      refuse(origin, status, out, err, /is not .*'s/)
    end
  end

  def test_production_serving_another_build_records_nothing
    scenario(prod_llms: "an older build\n") do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      refuse(origin, status, out, err, /llms.txt is not/)
    end
  end

  def test_a_403_without_a_challenge_has_no_fallback
    scenario(prod_manifest: :forbidden) do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      refuse(origin, status, out, err, /without a Cloudflare challenge/)
    end
  end

  def test_a_website_manifest_that_is_not_the_records_records_nothing
    scenario do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      bad = JSON.parse(manifest).merge("version" => "9.9.9").to_json + "\n"
      File.write(File.join(bin, "site/files/release.json"), bad)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(bad) })
      refuse(origin, status, out, err, /not what the release record describes/)
    end
  end

  def test_a_draft_or_tampered_github_release_records_nothing
    [{ draft: true }, { tamper: "MeowDisplay.dmg" }].each do |opts|
      scenario(release_json: release(**opts)) do |dir, origin, work, bin, manifest|
        @before = state_commits(origin)
        ev = evidence(work, bin, origin, dir)
        out, err, status = run_script(work, bin, origin, "--finish",
                                      { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
        refuse(origin, status, out, err, /still a draft|lacks recorded artifact/)
      end
    end
  end

  def test_a_direct_read_of_a_stale_manifest_records_nothing
    scenario(prod_manifest: nil) do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      stale = JSON.parse(manifest).merge("platforms" => {}, "sourceSha" => "0" * 40).to_json + "\n"
      web(bin, "#{PROD}/release.json", stale)
      out, err, status = run_script(work, bin, origin, "--finish")
      refuse(origin, status, out, err, /not what the release record describes/)
    end
  end

  def test_a_release_that_is_no_longer_latest_records_nothing
    scenario(latest: "v2.1.0") do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      refuse(origin, status, out, err, /Latest release is v2.1.0/)
    end
  end

  def test_an_interrupted_publication_without_a_pending_summary_can_be_finished
    mutate = lambda do |r|
      r["publication"].delete("pending")
      JSON.pretty_generate(r) + "\n"
    end
    scenario(mutate: mutate) do |dir, origin, work, bin, manifest|
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      assert status.success?, "#{out}\n#{err}"
      assert_equal "published", remote_state(origin).dig("publication", "stage")
    end
  end

  def test_a_refused_run_writes_nothing_even_for_a_differently_formatted_record
    mutate = ->(r) { JSON.generate(r) }
    scenario(mutate: mutate) do |dir, origin, work, bin, _m|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish", { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => "a" * 64 })
      refuse(origin, status, out, err, /is not .*'s/)
    end
  end

  def test_a_record_with_unreadable_required_platforms_records_nothing
    mutate = lambda do |r|
      r.delete("requiredPlatforms")
      JSON.pretty_generate(r) + "\n"
    end
    scenario(mutate: mutate) do |dir, origin, work, bin, manifest|
      @before = state_commits(origin)
      ev = evidence(work, bin, origin, dir)
      out, err, status = run_script(work, bin, origin, "--finish",
                                    { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) })
      refuse(origin, status, out, err, /cannot read the record's required platforms/)
    end
  end

  def test_a_second_run_changes_nothing
    scenario do |dir, origin, work, bin, manifest|
      ev = evidence(work, bin, origin, dir)
      env = { "SITE_EVIDENCE_DIR" => ev, "LIVE_RELEASE_SHA256" => Digest::SHA256.hexdigest(manifest) }
      _, _, first = run_script(work, bin, origin, "--finish", env)
      assert first.success?
      commits = state_commits(origin)
      out, err, second = run_script(work, bin, origin, "--finish", env)
      assert second.success?, "#{out}\n#{err}"
      assert_equal commits, state_commits(origin)
    end
  end
end
