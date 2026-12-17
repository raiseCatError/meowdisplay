# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "open3"
require "tmpdir"

# check-release-workflows.rb against deliberately broken copies of the real
# workflows: every safety property must be caught when it regresses.
class WorkflowChecksTest < Minitest::Test
  ROOT = File.expand_path("../../..", __dir__)
  CHECKER = File.join(ROOT, "scripts/release/check-release-workflows.rb")

  def check(mutations = {})
    Dir.mktmpdir do |dir|
      workflows = File.join(dir, "workflows")
      FileUtils.cp_r(File.join(ROOT, ".github/workflows"), workflows)
      sync = File.join(dir, "sync-reference.sh")
      FileUtils.cp(File.join(ROOT, "scripts/reference/sync-reference.sh"), sync)
      mutations.each do |file, (from, to)|
        path = file == "sync-reference.sh" ? sync : File.join(workflows, file)
        text = File.read(path)
        assert text.include?(from), "mutation target not found in #{file}: #{from}"
        File.write(path, text.sub(from, to))
      end
      out, status = Open3.capture2e("ruby", CHECKER, workflows, sync)
      [status.success?, out]
    end
  end

  def assert_caught(message, mutations)
    ok, out = check(mutations)
    refute ok, "not caught: #{mutations.inspect}\n#{out}"
    assert_includes out, message
  end

  def test_the_real_workflows_pass
    ok, out = check
    assert ok, out
  end

  # The third export compliance review: a workflow running pilot or deliver itself went around the
  # pinned Fastfile.
  def test_workflows_run_only_the_reviewed_fastlane_lanes
    upload = "          bundle exec fastlane ios upload_verified_ipa\n"
    lanes = "runs fastlane other than its reviewed lanes"
    tool = "names a store upload tool outside the reviewed fastlane lanes"
    assert_caught(lanes, "release-ios.yml" => [upload, "#{upload}          bundle exec fastlane pilot distribute\n"])
    assert_caught(tool, "release-ios.yml" => [upload, "#{upload}          bundle exec fastlane pilot distribute\n"])
    assert_caught(lanes, "release-ios.yml" => [upload, "          bundle exec fastlane ios upload_verified_ipa changelog:QA\n"])
    assert_caught(lanes, "release-ios.yml" => [upload, "          bundle exec fastlane run upload_to_testflight distribute_only:true\n"])
    assert_caught(lanes, "release-ios.yml" => [upload, "          bundle exec fastlane ios beta\n"])
    assert_caught(lanes, "release-ios.yml" => [upload, "          bundle exec fastlane ios upload_verified_ipa && fastlane deliver\n"])
    assert_caught(tool, "release-ios.yml" => [upload, "#{upload}          xcrun altool --upload-app -f x.ipa\n"])
    assert_caught(tool, "release-ios.yml" => [upload, "#{upload}          \"$(xcrun -f iTMSTransporter)\" -m upload\n"])
    assert_caught(lanes, "release-mac.yml" => ['bundle exec fastlane mac package_dmg "app:$APP"', 'bundle exec fastlane mac release'])
    assert_caught(lanes, "tests.yml" => ["run: ruby scripts/release/check-release-workflows.rb",
                                          "run: bundle exec fastlane ios build_candidate"])
    assert_caught("store uploads go through the reviewed fastlane lanes",
                  "release-ios.yml" => ["      - name: Check the IPA's export compliance keys\n",
                                        "      - uses: apple-actions/upload-testflight-build@v1\n      - name: Check the IPA's export compliance keys\n"])
  end

  # Fourth review, B1: the reviewed command run from another folder, or with another Gemfile, would
  # read another Fastfile or plugins.
  def test_fastlane_runs_from_the_repository_root_with_the_reviewed_gemfile
    step = "      - name: Upload the verified binary\n"
    where = "release-ios.yml: job upload: runs fastlane, so step \"Upload the verified binary\""
    assert_caught("#{where} must not set working-directory or shell",
                  "release-ios.yml" => [step, "#{step}        working-directory: scripts/release\n"])
    assert_caught("#{where} must not change directory",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          cd scripts/release\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not change directory",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          true && pushd scripts/release\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not set BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          IPA: ${{ runner.temp }}/ipa/OpenSidecariOS.ipa\n",
                                        "          IPA: ${{ runner.temp }}/ipa/OpenSidecariOS.ipa\n          BUNDLE_GEMFILE: scripts/release/Gemfile\n"])
    assert_caught("must not mention FASTLANE_HIDE_TIMESTAMP",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          echo FASTLANE_HIDE_TIMESTAMP=1 >> \"$GITHUB_ENV\"\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not mention BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          BUNDLE_GEMFILE=scripts/release/Gemfile bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not mention BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          export BUND\\\n          LE_GEMFILE=scripts/release/Gemfile\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not mention BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          export BUNDLE_GEMFILE=scripts/release/Gemfile\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not mention BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          BUNDLE_GEMFILE=scripts/release/Gemfile \\\n            bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("#{where} must not mention BUNDLE_GEMFILE",
                  "release-ios.yml" => ["          bundle exec fastlane ios upload_verified_ipa\n",
                                        "          {\n            echo BUNDLE_GEMFILE=scripts/release/Gemfile\n          } >> \"$GITHUB_ENV\"\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("release-ios.yml: job upload: runs fastlane, so its workflow's environment must not set BUNDLE_GEMFILE",
                  "release-ios.yml" => ["permissions: {}\n", "permissions: {}\nenv:\n  BUNDLE_GEMFILE: scripts/release/Gemfile\n"])
    assert_caught("release-ios.yml: job number: runs fastlane, so it and its workflow must not set a default working-directory",
                  "release-ios.yml" => ["permissions: {}\n", "permissions: {}\ndefaults:\n  run:\n    working-directory: scripts/release\n"])
    assert_caught("release-ios.yml: job upload: runs fastlane, so it and its workflow must not set a default working-directory",
                  "release-ios.yml" => ["    environment: ios-upload\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6\n        with:\n          ref: ${{ inputs.sha }}\n          persist-credentials: false\n      - name: Select Xcode (.xcode-version)\n        run: scripts/ci/select-xcode.sh\n      - name: Environment is protected\n        env:\n          GH_TOKEN: ${{ github.token }}\n        run: scripts/release/check-environment.sh ios-upload\n      - name: The IPA's",
                                        "    environment: ios-upload\n    defaults:\n      run:\n        working-directory: scripts/release\n    permissions:\n      contents: read\n    steps:\n      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6\n        with:\n          ref: ${{ inputs.sha }}\n          persist-credentials: false\n      - name: Select Xcode (.xcode-version)\n        run: scripts/ci/select-xcode.sh\n      - name: Environment is protected\n        env:\n          GH_TOKEN: ${{ github.token }}\n        run: scripts/release/check-environment.sh ios-upload\n      - name: The IPA's"])
  end

  def test_release_state_writes_need_the_release_apps_contents_only_token
    assert_caught("release-candidate.yml: job plan writes the release state without the release App's contents-only token",
                  "release-candidate.yml" => ["permission-contents: write", "permission-contents: write\n          permission-pull-requests: write"])
    assert_caught("writes the release state without RELEASE_STATE_TOKEN",
                  "release-ios.yml" => ["RELEASE_STATE_TOKEN: ${{ steps.state-token.outputs.token }}", "NOT_THE_TOKEN: x"])
    assert_caught("release-mac.yml: job record uses secrets outside an allowed environment",
                  "release-mac.yml" => ["environment: release-state", "environment: release-elsewhere"])
    assert_caught("publish-mac must not use secrets other than the release App key",
                  "release-publish.yml" => ["private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n          permission-contents: write\n      - name: Gate and start",
                                            "private-key: ${{ secrets.SPARKLE_PRIVATE_KEY }}\n          permission-contents: write\n      - name: Gate and start"])
  end

  def test_the_dry_run_must_prove_release_state_access
    assert_caught("must prove in a release-state job that only the release App writes release-state",
                  "release-dry-run.yml" => ["run: scripts/release/check-release-state-access.sh", "run: true"])
  end

  def test_the_dry_run_must_prove_the_developer_id_private_key_imports
    msg = "must prove in a release-build job that the Developer ID identity in match imports with its private key"
    f = "release-dry-run.yml"
    assert_caught(msg, f => ["run: scripts/release/check-developer-id-identity.sh",
                             "run: bundle exec fastlane run match type:developer_id readonly:true"])
    assert_caught(msg, f => ["run: scripts/release/check-developer-id-identity.sh", "run: true"])
  end

  def test_the_dry_run_checks_the_website_app_without_publishing
    msg = "must prove in a website-update job that the website App's publish token can be minted"
    f = "release-dry-run.yml"
    assert_caught(msg, f => ["run: scripts/release/check-website-app-access.sh .github/release-config.json", "run: true"])
    assert_caught(msg, f => ["permission-pull-requests: write\n      # The whole installation",
                             "permission-pull-requests: write\n          permission-administration: write\n      # The whole installation"])
    assert_caught(msg, f => ["repositories: MeowDisplayWebsite\n          permission-contents: write\n          permission-pull-requests: write\n      # The whole",
                             "repositories: MeowDisplayWebsite,meowdisplay\n          permission-contents: write\n          permission-pull-requests: write\n      # The whole"])
    assert_caught(msg, f => ["client-id: ${{ vars.WEBSITE_APP_CLIENT_ID }}\n          private-key: ${{ secrets.WEBSITE_APP_PRIVATE_KEY }}\n          owner: raiseCatError\n          repositories",
                             "client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}\n          private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n          owner: raiseCatError\n          repositories"])
    assert_caught("must not run update-website.sh",
                  f => ["run: scripts/release/check-website-app-access.sh .github/release-config.json",
                        "run: scripts/release/check-website-app-access.sh .github/release-config.json && scripts/release/update-website.sh m c 9.9.9"])
  end

  def test_the_access_check_stays_narrow
    f = "release-state-access.yml"
    assert_caught("#{f}: must run only on workflow_dispatch",
                  f => ["on:\n  workflow_dispatch:\n", "on:\n  workflow_dispatch:\n  push:\n"])
    assert_caught("#{f}: its job must use the release-state-check environment",
                  f => ["environment: release-state-check", "environment: release-state"])
    assert_caught("#{f}: its first step must reject any ref but the default branch",
                  f => ['if [ "$GITHUB_REF" != "refs/heads/$DEFAULT_BRANCH" ]; then', "if false; then"])
    assert_caught("#{f}: must check that release-state-check allows main only",
                  f => ["release-state-check --branches main", "release-state-check --branches 'release/*'"])
    assert_caught("#{f}: its only secret is the release App key",
                  f => ["RELEASE_APP_PRIVATE_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}", "RELEASE_APP_PRIVATE_KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}"])
    assert_caught("#{f}: must only run check-release-state-access.sh",
                  f => ["run: scripts/release/check-release-state-access.sh", "run: scripts/release/check-release-state-access.sh && scripts/release/release-state.sh 9.9.9 init STATE"])
  end

  def test_the_monitor_pre_check_stays_read_only
    msg = "its pending job must be read-only"
    assert_caught(msg, "release-monitor.yml" => ["  pending:\n    if:", "  pending:\n    environment: release-stores\n    if:"])
    assert_caught(msg, "release-monitor.yml" => ["    permissions:\n      contents: read\n    outputs:", "    permissions:\n      contents: write\n    outputs:"])
    assert_caught(msg, "release-monitor.yml" => ["          GH_TOKEN: ${{ github.token }}\n        run: |\n          set -euo pipefail\n          repo=",
                                                 "          GH_TOKEN: ${{ secrets.PLAY_SERVICE_ACCOUNT_JSON }}\n        run: |\n          set -euo pipefail\n          repo="])
    assert_caught("the monitor job must run only when the pending job found an unfinished release",
                  "release-monitor.yml" => ["    needs: pending\n", ""])
  end

  def test_the_main_branch_preflight_holds_no_credential
    msg = "must hold no credential"
    f = "release-preflight.yml"
    assert_caught(msg, f => ["  tooling:\n    runs-on: ubuntu-latest\n", "  tooling:\n    runs-on: ubuntu-latest\n    environment: release-build\n"])
    assert_caught(msg, f => ["          GH_TOKEN: ${{ github.token }}\n          DEFAULT_BRANCH",
                             "          GH_TOKEN: ${{ secrets.MATCH_PASSWORD }}\n          DEFAULT_BRANCH"])
    assert_caught(msg, f => ["  published-baseline:\n    needs: tooling\n    runs-on: xcode-27\n    permissions:\n      contents: read\n",
                             "  published-baseline:\n    needs: tooling\n    runs-on: xcode-27\n    permissions:\n      contents: write\n"])
    assert_caught("must be workflow_dispatch only", f => ["on:\n  workflow_dispatch:\n", "on:\n  workflow_dispatch:\n  push:\n"])
  end

  def test_secrets_outside_the_release_workflows_are_caught
    assert_caught("pr-title.yml: uses secrets; only release workflows may",
                  "pr-title.yml" => ["secrets.GITHUB_TOKEN", "secrets.SPARKLE_PRIVATE_KEY"])
  end

  def test_a_release_from_the_wrong_branch_is_caught
    assert_caught("guard must reject any ref but release/<version>",
                  "release-publish.yml" => ['"refs/heads/release/$VERSION") ;;', 'refs/heads/*) ;;'])
    assert_caught("must run only on push to release/**",
                  "release-candidate.yml" => ["branches: ['release/**']", "branches: ['**']"])
    assert_caught("release-please must target the release branch it runs on",
                  "release-pr.yml" => ["target-branch: ${{ github.ref_name }}", "target-branch: main"])
  end

  def test_publishing_an_older_commit_is_caught
    assert_caught("guard must require the branch to be at the candidate commit",
                  "release-publish.yml" => ['[ "$GITHUB_SHA" = "$SHA" ] ||', "true ||"])
    assert_caught("plan must record the candidate SHA before anything builds",
                  "release-candidate.yml" => ['candidate STATE --sha "$GITHUB_SHA"', 'candidate STATE --sha "$OLD"'])
  end

  def test_publishing_without_passing_tests_is_caught
    assert_caught("guard must check that Tests passed on the candidate commit",
                  "release-publish.yml" => ['promotion_gate.py verify "$SHA" "release/$VERSION"',
                                            'promotion_gate.py verify "$SHA" "release/2.0.0"'])
    assert_caught("guard must check that Tests passed on the candidate commit",
                  "release-publish.yml" => ["      actions: read\n    steps:\n      - name: Only release",
                                            "    steps:\n      - name: Only release"])
  end

  def test_an_incomplete_latest_release_is_caught
    assert_caught("publish-mac must create the release as a draft first",
                  "release-publish.yml" => ['--draft --target "$SHA"', '--target "$SHA"'])
    assert_caught("publish-mac must verify the draft's assets before Latest",
                  "release-publish.yml" => ['gh release download "v$VERSION"', 'echo download "v$VERSION"'])
    assert_caught("publish-mac must sort expected draft asset names with LC_ALL=C sort",
                  "release-publish.yml" => ['LC_ALL=C sort', 'sort'])
    assert_caught("publish-mac must revert Latest when the live feeds don't verify",
                  "release-publish.yml" => ['--draft=true', '--draft=false-ish'])
    assert_caught("publish-mac must open the gate (publish start) before publishing",
                  "release-publish.yml" => ["publish start STATE", "summary STATE"])
    assert_caught("authorize-resume must hold the release-publish approval",
                  "release-publish.yml" => ["run: scripts/release/check-environment.sh release-publish --require-reviewers",
                                            "run: scripts/release/check-environment.sh release-publish"])
    assert_caught("verify-resume must run only after authorize-resume",
                  "release-publish.yml" => ["needs: [guard, authorize-resume]", "needs: [guard]"])
    assert_caught("verify-resume must check the live artifacts against the recorded hashes",
                  "release-publish.yml" => ["sha256sum -c expected.sha256", "true expected.sha256"])
    assert_caught("verify-resume must find a successful publish-mac job",
                  "release-publish.yml" => ['.conclusion == "success")', '.conclusion != "")'])
    assert_caught("verify-stores must confirm store approvals live",
                  "release-publish.yml" => ["state verify-live STATE", "state summary STATE"])
    assert_caught("releases store versions without depending on publish-mac, authorize-resume and verify-resume",
                  "release-publish.yml" => ["needs: [guard, publish-mac, verify-resume]", "needs: [guard, publish-mac]"])
    assert_caught("must run only after publish-mac, or on resume only after verify-resume succeeded",
                  "release-publish.yml" => ["(inputs.resume && needs.verify-resume.result == 'success')", "inputs.resume"])
    assert_caught("only publish-mac may touch tags, releases or assets",
                  "release-publish.yml" => ["out=$(scripts/release/release-state.sh", "gh release edit v0 --latest\n          out=$(scripts/release/release-state.sh"])
  end

  def test_unreviewed_publication_is_caught
    assert_caught("publish-mac must check release-publish's reviewers before the gate",
                  "release-publish.yml" => ["scripts/release/check-environment.sh release-publish --require-reviewers",
                                            "scripts/release/check-environment.sh release-publish"])
    assert_caught("may skip the reviewer check only when both auto-publish switches are set",
                  "release-publish.yml" => ['[ "$AUTO_SWITCH" = auto-publish-after-approval ]', "true"])
  end

  def test_an_older_sparkle_build_or_an_incompatible_key_is_caught
    assert_caught("key-continuity must check the build number against the live feeds",
                  "release-mac.yml" => ['scripts/release/check-build-number.sh "$VERSION" "$LIVE_FEED_BASE/$SENDER_FEED"', "true"])
    assert_caught("key-continuity must check the Sparkle key against the published apps",
                  "release-mac.yml" => ["scripts/release/check-sparkle-key.sh", "scripts/release/true.sh"])
    assert_caught("staged feeds must be kept 30 days",
                  "release-mac.yml" => ["          name: feeds\n          path: feeds/\n          retention-days: 30",
                                        "          name: feeds\n          path: feeds/\n          retention-days: 3"])
  end

  def test_the_shipped_dmgs_meowtailnet_is_checked_against_the_verified_build
    msg = "verify-artifacts must stage the verified MeowTailnet reference"
    assert_caught(msg, "release-mac.yml" => ["needs: [package, tailnet-framework]", "needs: [package]"])
    assert_caught(msg, "release-mac.yml" => ['echo "MEOW_TAILNET_REFERENCE=$reference" >> "$GITHUB_ENV"' + "\n      - name: Verify both DMGs", "true\n      - name: Verify both DMGs"])
    assert_caught(msg, "release-mac.yml" => ['echo "$SHA256  $RUNNER_TEMP/meowtailnet/meowtailnet.tgz" | shasum -a 256 -c -' + "\n          reference=\"$RUNNER_TEMP/meowtailnet-reference\"\n          rm -rf \"$reference\" && mkdir -p \"$reference\"\n          tar -xzf \"$RUNNER_TEMP/meowtailnet/meowtailnet.tgz\" -C \"$reference\"\n          scripts/tailscale/verify-framework.sh \"$reference\"\n          echo \"MEOW_TAILNET_REFERENCE", "reference=x\n          echo \"MEOW_TAILNET_REFERENCE"])
    skip = "skips the MeowTailnet identity check without first proving the DMGs are the verified candidate's"
    assert_caught("release-publish.yml: job publish-mac #{skip}",
                  "release-publish.yml" => ["shasum -a 256 --strict -c verified/verified-dmgs.sha256\n", "true\n"])
    # The release state's digests (expected.sha256) are not verify-artifacts' own.
    assert_caught("release-publish.yml: job publish-mac #{skip}",
                  "release-publish.yml" => ["shasum -a 256 --strict -c verified/verified-dmgs.sha256\n", "shasum -a 256 -c expected.sha256\n"])
    assert_caught("release-publish.yml: job publish-mac #{skip}",
                  "release-publish.yml" => ["name: mac-verified-dmgs\n          path: verified", "name: mac-verified-dmgs\n          path: elsewhere"])
    assert_caught("release-publish.yml: job publish-mac #{skip}",
                  "release-publish.yml" => ["name: mac-verified-dmgs\n          path: verified\n          run-id: ${{ steps.candidate.outputs.run_id }}",
                                            "name: mac-verified-dmgs\n          path: verified"])
    assert_caught("release-mac.yml: job verify-artifacts #{skip}",
                  "release-mac.yml" => ["set -euo pipefail\n          . scripts/release/baseline.env\n          scripts/release/published-baseline.sh",
                                        "set -euo pipefail\n          export MEOW_TAILNET_CHECKED_BY_DIGEST=1\n          . scripts/release/baseline.env\n          scripts/release/published-baseline.sh"])
  end

  # Review R-011 Medium 2: publication's exception holds the DMGs to the bytes verify-artifacts checked,
  # by digests that job wrote, and the release state records only those bytes.
  def test_publication_is_bound_to_the_bytes_verify_artifacts_checked
    msg = "verify-artifacts must write the digests of the DMGs it verified, after verifying them, and upload them as mac-verified-dmgs"
    assert_caught(msg, "release-mac.yml" => ["name: mac-verified-dmgs", "name: mac-digests"])
    assert_caught(msg, "release-mac.yml" => ['shasum -a 256 "dist/$SENDER_DMG" "dist/$RECEIVER_DMG" > "$RUNNER_TEMP/mac-verified/verified-dmgs.sha256"',
                                             'shasum -a 256 dist/*.dmg > "$RUNNER_TEMP/mac-verified/verified-dmgs.sha256"'])
    assert_caught(msg, "release-mac.yml" => ["path: ${{ runner.temp }}/mac-verified/verified-dmgs.sha256", "path: dist"])
    assert_caught("job sign uploads mac-verified-dmgs, which only release-mac.yml verify-artifacts may",
                  "release-mac.yml" => ["\n  notarize:\n", "\n      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2\n" \
                                        "        with:\n          name: mac-verified-dmgs\n          path: x\n\n  notarize:\n"])
    assert_caught("no artifact upload may overwrite another",
                  "release-mac.yml" => ["name: mac-verified-dmgs\n", "name: mac-verified-dmgs\n          overwrite: true\n"])
    rec = "record must check the DMGs against verify-artifacts' digests before recording them"
    assert_caught(rec, "release-mac.yml" => ["needs: [verify-artifacts, verify-feeds]\n    if: always()", "needs: verify-feeds\n    if: always()"])
    assert_caught(rec, "release-mac.yml" => ["SENDER_SHA256: ${{ needs.verify-artifacts.outputs.sender_sha256 }}\n          RECEIVER_SHA256: ${{ needs.verify-artifacts.outputs.receiver_sha256 }}\n          SENDER_FEED",
                                             "SENDER_SHA256: ${{ needs.verify-feeds.outputs.sender_feed_sha256 }}\n          RECEIVER_SHA256: ${{ needs.verify-artifacts.outputs.receiver_sha256 }}\n          SENDER_FEED"])
    assert_caught(rec, "release-mac.yml" => ['"$RECEIVER_FEED_SHA256" "dist/$RECEIVER_FEED" | shasum -a 256 --strict -c -', '"$RECEIVER_FEED_SHA256" "dist/$RECEIVER_FEED" | true'])
  end

  # Review R-011 Medium 3: the IPA is checked on a runner the build never touched, then exactly those
  # bytes are uploaded.
  def test_the_ipa_is_verified_apart_from_its_build_and_uploaded_as_verified
    sep = "the iOS candidate must be built (build), verified (verify-ipa) and uploaded (upload) in separate jobs"
    assert_caught(sep, "release-ios.yml" => ["  verify-ipa:\n", "  check-ipa:\n"])
    assert_caught("build must build and sign, not upload",
                  "release-ios.yml" => ["bundle exec fastlane ios build_candidate\n", "bundle exec fastlane ios build_candidate\n          bundle exec fastlane ios upload_verified_ipa\n"])
    assert_caught("verify-ipa must hold no credential",
                  "release-ios.yml" => ["  verify-ipa:\n    needs: [number, build, tailnet-framework]\n", "  verify-ipa:\n    needs: [number, build, tailnet-framework]\n    environment: ios-upload\n"])
    v = "verify-ipa must take the IPA by artifact id, stage its own MeowTailnet reference by digest, then verify the IPA"
    assert_caught(v, "release-ios.yml" => ["  verify-ipa:\n    needs: [number, build, tailnet-framework]\n", "  verify-ipa:\n    needs: [number, build]\n"])
    assert_caught(v, "release-ios.yml" => ['echo "$IPA_SHA256  $ipa" | shasum -a 256 -c -', "true"])
    assert_caught(v, "release-ios.yml" => ["      - name: Verify the IPA\n        id: verify\n        env:\n          IPA_SHA256: ${{ needs.build.outputs.ipa_sha256 }}",
                                           "      - name: Verify the IPA\n        id: verify\n        env:\n          IPA_SHA256: ${{ needs.verify-ipa.outputs.ipa_sha256 }}"])
    assert_caught("job verify-ipa: verifying the IPA must run unconditionally",
                  "release-ios.yml" => ["      - name: Verify the IPA\n        id: verify\n", "      - name: Verify the IPA\n        id: verify\n        continue-on-error: true\n"])
    assert_caught("job verify-ipa: staging the MeowTailnet reference must run unconditionally",
                  "release-ios.yml" => ["      - name: Stage the verified MeowTailnet reference\n        env:", "      - name: Stage the verified MeowTailnet reference\n        if: ${{ false }}\n        env:"])
    ec = "verify-ipa must check the IPA's export compliance keys in a step of its own after verifying the IPA"
    step = "      - name: Check the IPA's export compliance keys\n        run: "
    check = 'python3 scripts/ci/export_compliance.py ipa "$RUNNER_TEMP/ipa/OpenSidecariOS.ipa"'
    assert_caught(ec, "release-ios.yml" => ["#{step}#{check}\n", ""])
    assert_caught(ec, "release-ios.yml" => [check, "echo #{check}"])
    assert_caught(ec, "release-ios.yml" => [check, "#{check} || true"])
    assert_caught(ec, "release-ios.yml" => [check, "if false; then #{check}; fi"])
    assert_caught(ec, "release-ios.yml" => [step, "      - name: Check the IPA's export compliance keys\n        if: ${{ false }}\n        run: "])
    assert_caught(ec, "release-ios.yml" => [step, "      - name: Check the IPA's export compliance keys\n        continue-on-error: true\n        run: "])
    assert_caught(ec, "release-ios.yml" => [step, "      - name: Check the IPA's export compliance keys\n        shell: sh\n        run: "])
    assert_caught(ec, "release-ios.yml" => [step, "      - name: Check the IPA's export compliance keys\n        env:\n          PATH: /nowhere\n        run: "])
    up = "upload must check the IPA against verify-ipa's digest before uploading it"
    assert_caught(up, "release-ios.yml" => ["  upload:\n    needs: [build, verify-ipa]\n", "  upload:\n    needs: [build]\n"])
    assert_caught(up, "release-ios.yml" => ['echo "$IPA_SHA256  $IPA" | shasum -a 256 -c -' + "\n          bundle exec", "bundle exec"])
    assert_caught("upload must not build or sign",
                  "release-ios.yml" => ["bundle exec fastlane ios upload_verified_ipa", "bundle exec fastlane ios build_candidate && bundle exec fastlane ios upload_verified_ipa"])
    assert_caught("job verify-ipa uploads ios-ipa, which only release-ios.yml build may",
                  "release-ios.yml" => ["      - name: Verify the IPA\n", "      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2\n" \
                                        "        with:\n          name: ios-ipa\n          path: x\n      - name: Verify the IPA\n"])
  end

  # Review R-017: the findings on the R-011 corrections.
  def test_the_build_holds_no_upload_credential
    key = "          APP_STORE_CONNECT_KEY_ID: ${{ secrets.APP_STORE_CONNECT_KEY_ID }}\n"
    assert_caught("build must not hold the App Store Connect key",
                  "release-ios.yml" => ["          APP_BUILD_NUMBER: ${{ needs.number.outputs.build }}\n", "          APP_BUILD_NUMBER: ${{ needs.number.outputs.build }}\n#{key}"])
    assert_caught("job verify-ipa must not hold the App Store Connect key",
                  "release-ios.yml" => ["          IPA_SHA256: ${{ needs.build.outputs.ipa_sha256 }}\n          VERSION", "          IPA_SHA256: ${{ needs.build.outputs.ipa_sha256 }}\n#{key}          VERSION"])
    n = "number must look up the build number (fastlane ios next_build_number) with the App Store Connect key only"
    assert_caught(n, "release-ios.yml" => ["  number:\n", "  build-number:\n"])
    assert_caught(n, "release-ios.yml" => ["          APP_MARKETING_VERSION: ${{ inputs.version }}\n          APP_STORE_CONNECT_KEY_ID",
                                           "          APP_MARKETING_VERSION: ${{ inputs.version }}\n          MATCH_PASSWORD: ${{ secrets.MATCH_PASSWORD }}\n          APP_STORE_CONNECT_KEY_ID"])
    assert_caught(n, "release-ios.yml" => ["bundle exec fastlane ios next_build_number\n", "bundle exec fastlane ios next_build_number\n          bundle exec fastlane ios build_candidate\n"])
    assert_caught("build must build with number's build number (APP_BUILD_NUMBER)",
                  "release-ios.yml" => ["APP_BUILD_NUMBER: ${{ needs.number.outputs.build }}", "APP_BUILD_NUMBER: '7'"])
  end

  def test_verify_ipas_outputs_come_from_its_checked_ipa
    o = "verify-ipa's outputs must be written by its check step after it verified the IPA, its bundle id, version and build"
    assert_caught(o, "release-ios.yml" => ["      ipa_sha256: ${{ steps.verify.outputs.ipa_sha256 }}\n", "      ipa_sha256: ${{ needs.build.outputs.ipa_sha256 }}\n"])
    assert_caught(o, "release-ios.yml" => ["      build: ${{ steps.verify.outputs.build }}\n", "      build: ${{ needs.number.outputs.build }}\n"])
    assert_caught(o, "release-ios.yml" => ['[[ "$(plist CFBundleIdentifier)" == com.raisecaterror.meowdisplay.ios ]]', "true"])
    assert_caught(o, "release-ios.yml" => ['[[ "$(plist CFBundleShortVersionString)" == "$VERSION" ]]', "true"])
    assert_caught(o, "release-ios.yml" => ['"$(plist CFBundleVersion)" == "$BUILD"', "true"])
    assert_caught(o, "release-ios.yml" => ["          BUILD: ${{ needs.number.outputs.build }}\n", "          BUILD: ${{ needs.build.outputs.build }}\n"])
    assert_caught("record must record the build and digest verify-ipa read from the IPA",
                  "release-ios.yml" => ["BUILD: ${{ needs.verify-ipa.outputs.build }}", "BUILD: ${{ needs.build.outputs.build }}"])
    assert_caught("verify-ipa must refuse an empty or non-numeric IPA artifact id before downloading",
                  "release-ios.yml" => ["      - name: The IPA's artifact id is an id\n", "      - name: The IPA's artifact id is an id\n        continue-on-error: true\n"])
  end

  def test_malformed_digest_lines_are_refused
    assert_caught("skips the MeowTailnet identity check without first proving",
                  "release-publish.yml" => ["shasum -a 256 --strict -c verified/verified-dmgs.sha256\n", "shasum -a 256 -c verified/verified-dmgs.sha256\n"])
    assert_caught("record must check the DMGs against verify-artifacts' digests before recording them",
                  "release-mac.yml" => ['"dist/$RECEIVER_FEED" | shasum -a 256 --strict -c -', '"dist/$RECEIVER_FEED" | shasum -a 256 -c -'])
  end

  def test_the_checker_reads_past_masking_comments_and_default_shells
    env = "release-ios.yml: job number: check-environment.sh ios-upload must run unconditionally"
    assert_caught(env, "release-ios.yml" => ["run: scripts/release/check-environment.sh ios-upload", "run: 'scripts/release/check-environment.sh ios-upload || :'"])
    assert_caught(env, "release-ios.yml" => ["run: scripts/release/check-environment.sh ios-upload", "run: scripts/release/check-environment.sh ios-upload || exit"])
    assert_caught(env, "release-ios.yml" => ["run: scripts/release/check-environment.sh ios-upload", "run: scripts/release/check-environment.sh ios-upload || { exit 0; }"])
    assert_caught("upload must check the IPA against verify-ipa's digest before uploading it",
                  "release-ios.yml" => ['echo "$IPA_SHA256  $IPA" | shasum -a 256 -c -' + "\n          bundle exec", '# echo "$IPA_SHA256  $IPA" | shasum -a 256 -c -' + "\n          bundle exec"])
    assert_caught("upload must check the IPA against verify-ipa's digest before uploading it",
                  "release-ios.yml" => ['echo "$IPA_SHA256  $IPA" | shasum -a 256 -c -' + "\n          bundle exec", 'true # echo "$IPA_SHA256  $IPA" | shasum -a 256 -c -' + "\n          bundle exec"])
    assert_caught("the workflow sets the default shell to \"sh\"", "release-ios.yml" => ["permissions: {}\n", "permissions: {}\ndefaults:\n  run:\n    shell: sh\n"])
    assert_caught("job verify-ipa sets the default shell to \"sh\"",
                  "release-ios.yml" => ["  verify-ipa:\n    needs: [number, build, tailnet-framework]\n", "  verify-ipa:\n    needs: [number, build, tailnet-framework]\n    defaults:\n      run:\n        shell: sh\n"])
    ok, out = check("release-ios.yml" => ["permissions: {}\n", "permissions: {}\ndefaults:\n  run:\n    shell: bash\n"])
    assert ok, out
  end

  def test_verified_artifacts_cannot_be_skipped_or_shadowed
    assert_caught("the mac-verified-dmgs upload must run unconditionally",
                  "release-mac.yml" => ["        with:\n          name: mac-verified-dmgs\n", "        continue-on-error: true\n        with:\n          name: mac-verified-dmgs\n"])
    assert_caught("the ios-ipa upload must run unconditionally",
                  "release-ios.yml" => ["        id: ipa\n        with:\n          name: ios-ipa\n", "        id: ipa\n        if: ${{ success() }}\n        with:\n          name: ios-ipa\n"])
    assert_caught("needs a literal prefix no verified artifact's name shares",
                  "release-ios.yml" => ["name: meowtailnet-ios-${{ github.run_attempt }}", "name: ${{ steps.build.outputs.artifact }}"])
    assert_caught("needs a literal prefix no verified artifact's name shares",
                  "release-mac.yml" => ["name: meowtailnet-mac-${{ github.run_attempt }}", "name: mac-${{ github.run_attempt }}"])
    assert_caught("job publish-mac: MEOW_TAILNET_CHECKED_BY_DIGEST may not be set in job-level env",
                  "release-publish.yml" => ["  publish-mac:\n", "  publish-mac:\n    env:\n      MEOW_TAILNET_CHECKED_BY_DIGEST: 1\n"])
    assert_caught("MEOW_TAILNET_CHECKED_BY_DIGEST may not be set in workflow-level env",
                  "release-publish.yml" => ["permissions: {}\n", "permissions: {}\nenv:\n  MEOW_TAILNET_CHECKED_BY_DIGEST: 1\n"])
  end

  # Review R-011 Medium 7: a required step must run, and its failure must fail the job.
  def test_required_entry_points_run_unconditionally
    assert_caught("release-ios.yml: job number: check-environment.sh ios-upload must run unconditionally",
                  "release-ios.yml" => ["      - name: Environment is protected\n        env:", "      - name: Environment is protected\n        if: ${{ false }}\n        env:"])
    assert_caught("release-mac.yml: job key-continuity: check-environment.sh release-build must run unconditionally",
                  "release-mac.yml" => ["run: scripts/release/check-environment.sh release-build", "run: scripts/release/check-environment.sh release-build || true"])
    assert_caught("release-mac.yml: job key-continuity: check-environment.sh release-build must run unconditionally",
                  "release-mac.yml" => ["        run: scripts/release/check-environment.sh release-build\n", "        continue-on-error: true\n        run: scripts/release/check-environment.sh release-build\n"])
    assert_caught("release-ios.yml: job build: the pinned XcodeGen installer must run unconditionally",
                  "release-ios.yml" => ["          set -euo pipefail\n          xcodegen=$(scripts/ci/install-xcodegen.sh)", "          xcodegen=$(scripts/ci/install-xcodegen.sh) | cat"])
    assert_caught("tests.yml: job mac-tests: the pinned XcodeGen installer must run unconditionally",
                  "tests.yml" => ["      - name: Install XcodeGen (pinned, scripts/ci/xcodegen.env)\n        run: |\n          scripts/ci/install-xcodegen.sh\n",
                                  "      - name: Install XcodeGen (pinned, scripts/ci/xcodegen.env)\n        if: ${{ github.event_name == 'never' }}\n        run: |\n          scripts/ci/install-xcodegen.sh\n"])
    assert_caught("release-mac.yml: job sign (environment release-build) runs xcodegen from PATH",
                  "release-mac.yml" => ['"$xcodegen" generate', "xcodegen generate"])
    assert_caught("job verify-artifacts: verifying the DMGs must run unconditionally",
                  "release-mac.yml" => ["      - name: Verify both DMGs against the published baseline\n        id: verify\n",
                                        "      - name: Verify both DMGs against the published baseline\n        id: verify\n        shell: sh\n"])
  end

  def test_credentialed_jobs_take_tools_pinned
    assert_caught("release-mac.yml: job sign (environment release-build) installs from a mutable source (brew install)",
                  "release-mac.yml" => ['xcodegen=$(scripts/ci/install-xcodegen.sh)', "brew install xcodegen\n          xcodegen=$(scripts/ci/install-xcodegen.sh)"])
    assert_caught("release-ios.yml: job build (environment ios-upload) installs from a mutable source (pip install)",
                  "release-ios.yml" => ['xcodegen=$(scripts/ci/install-xcodegen.sh)', "pip install xcodegen\n          xcodegen=$(scripts/ci/install-xcodegen.sh)"])
    assert_caught("release-mac.yml: job sign (environment release-build) runs xcodegen from PATH",
                  "release-mac.yml" => ['xcodegen=$(scripts/ci/install-xcodegen.sh)', "xcodegen generate\n          xcodegen=$(scripts/ci/install-xcodegen.sh)"])
    assert_caught("tests.yml: job mac-tests runs xcodegen without the pinned scripts/ci/install-xcodegen.sh",
                  "tests.yml" => ["scripts/ci/install-xcodegen.sh\n          xcodebuild -version", "brew install xcodegen\n          xcodebuild -version"])
  end

  def test_secrets_outside_a_checked_environment_are_caught
    assert_caught("uses secrets outside an allowed environment",
                  "release-pr.yml" => ["    environment: release-pr\n", ""])
    assert_caught("must run check-environment.sh ios-upload before using secrets",
                  "release-ios.yml" => ["run: scripts/release/check-environment.sh ios-upload", "run: true"])
    assert_caught("must run check-environment.sh release-pr before using secrets",
                  "release-publish.yml" => ["run: scripts/release/check-environment.sh release-pr", "run: true"])
  end

  def test_secrets_used_after_a_failed_environment_check_are_caught
    assert_caught("uses secrets even when check-environment.sh failed",
                  "release-dry-run.yml" => ["if: ${{ !cancelled() && steps.protected.outcome == 'success' }}\n        env:\n          DEVELOPMENT_TEAM",
                                            "if: ${{ !cancelled() }}\n        env:\n          DEVELOPMENT_TEAM"])
    assert_caught("exposes secrets in job-level env",
                  "release-dry-run.yml" => ["    environment: release-build\n",
                                            "    environment: release-build\n    env:\n      KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}\n"])
  end

  def test_the_external_reference_never_merges_or_imports_tags
    assert_caught("merges or proposes the external reference into MeowDisplay",
                  "tests.yml" => ["      - name: Workflows stay fail-closed",
                                  "      - name: sneak\n        run: git merge origin/reference/opendisplay\n      - name: Workflows stay fail-closed"])
    assert_caught("every fetch must use --no-tags",
                  "sync-reference.sh" => ['git_ fetch -q --no-tags "$external"', 'git_ fetch -q "$external"'])
    assert_caught("must push only reference/opendisplay, without force",
                  "sync-reference.sh" => ['git_ push -q "$origin"', 'git_ push -q --force "$origin"'])
    assert_caught("publishes (git push origin --tags)",
                  "reference-sync.yml" => ['run: scripts/reference/sync-reference.sh "$EXPECTED"',
                                           "run: git push origin --tags"])
  end

  def test_repository_setting_changes_are_caught
    assert_caught("changes repository settings",
                  "repository-guard.yml" => ["run: scripts/release/check-repository.sh",
                                             "run: gh repo edit --default-branch dev"])
    assert_caught("changes repository settings",
                  "release-monitor.yml" => ["state monitor STATE",
                                            "gh api -X PUT repos/x/y/rulesets/1 --input r.json\n            state monitor STATE"])
  end

  def test_schedules_stay_off_until_enabled
    assert_caught("must run on schedule only while vars.RELEASE_AUTOMATION is enabled",
                  "release-monitor.yml" => ["|| vars.RELEASE_AUTOMATION == 'enabled'", "|| true"])
    assert_caught("must run on schedule only while vars.REFERENCE_SYNC is enabled",
                  "reference-sync.yml" => ["|| vars.REFERENCE_SYNC == 'enabled'", ""])
  end

  def test_supply_chain_and_injection_rules_are_caught
    assert_caught("is not pinned to a commit SHA",
                  "release-ios.yml" => ["actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6", "actions/checkout@v6"])
    assert_caught("pass inputs through env, not ${{ }} inside run",
                  "release-publish.yml" => ['run: gh release edit "v$VERSION"', 'run: gh release edit "v${{ inputs.version }}"'])
    assert_caught("release-please must set skip-github-release: true",
                  "release-pr.yml" => ["skip-github-release: true", "skip-github-release: false"])
  end

  # The release state is written by GitHub Actions, so publication trusts
  # only the stores, the candidate run's provenance and its own checks.
  def test_forged_release_state_cannot_publish_unverified_artifacts
    assert_caught("publish-mac must check the candidate run's provenance before using its artifacts",
                  "release-publish.yml" => ['.github/workflows/release-candidate.yml $SHA release/$VERSION push', "anything"])
    assert_caught("publish-mac must verify the DMGs and feeds again before the draft",
                  "release-publish.yml" => ['scripts/release/verify-mac-artifact.sh "dist/$DMG"', 'true "dist/$DMG"'])
    assert_caught("publish-mac must wait for verify-stores (live store approvals)",
                  "release-publish.yml" => ["needs: [guard, verify-stores]", "needs: [guard]"])
    assert_caught("verify-stores must observe the stores live and then pass the gate",
                  "release-publish.yml" => ['state gate STATE --branch-head "$SHA"', "true"])
    assert_caught("only release workflows may touch the release state",
                  "repository-guard.yml" => ["run: scripts/release/check-repository.sh",
                                             "run: scripts/release/release-state.sh 2.0.0 record STATE"])
  end

  def test_platform_workflows_never_publish_or_submit
    assert_caught("touches a store's review or release",
                  "release-ios.yml" => ["bundle exec fastlane ios upload_verified_ipa", "bundle exec fastlane ios release && submit_for_review"])
    assert_caught("stores must wait for publish-mac (or a resume)",
                  "release-publish.yml" => ["(!inputs.resume && needs.publish-mac.result == 'success')", "(true)"])
  end

  # Run 43117186436: the recovery workflow ran reconcile-mac-release.sh
  # directly while Git tracked it as 100644, and every check still passed.
  def test_a_directly_run_script_must_be_tracked_executable
    Dir.mktmpdir do |repo|
      system("git", "init", "-q", repo, exception: true)
      index, status = Open3.capture2("git", "-C", ROOT, "ls-files", "-s", "--", "scripts")
      assert status.success?
      flipped = index.sub(/^100755 (\h+ 0\tscripts\/release\/reconcile-mac-release\.sh)$/, '100644 \\1')
      refute_equal index, flipped, "fixture: reconcile-mac-release.sh is not 100755 in the real index"
      _, status = Open3.capture2("git", "-C", repo, "update-index", "--add", "--info-only", "--index-info", stdin_data: flipped)
      assert status.success?
      out, status = Open3.capture2e({ "MEOW_REPO_ROOT" => repo }, "ruby", CHECKER)
      refute status.success?, out
      assert_includes out, "recover-mac-release.yml: job verify runs scripts/release/reconcile-mac-release.sh directly, but Git tracks it as 100644"
      assert_includes out, "scripts/release/reconcile-mac-release.sh: tracked as 100644"
    end
  end

  def test_recovery_publication_stays_behind_its_gates
    f = "recover-mac-release.yml"
    assert_caught("the publish step must run only for action == 'publish'",
                  f => ["        if: ${{ inputs.action == 'publish' }}\n        env:\n          GH_TOKEN: ${{ github.token }}\n          VERSION: ${{ inputs.version }}\n          CANDIDATE_SHA: ${{ inputs.candidate_sha }}\n          DRAFT_ID",
                        "        env:\n          GH_TOKEN: ${{ github.token }}\n          VERSION: ${{ inputs.version }}\n          CANDIDATE_SHA: ${{ inputs.candidate_sha }}\n          DRAFT_ID"])
    assert_caught("verify job must hold no credential",
                  f => ["    runs-on: xcode-27\n    permissions:\n      contents: read\n    steps:",
                        "    runs-on: xcode-27\n    permissions:\n      contents: write\n    steps:"])
    assert_caught("step \"Finish publication (website serves release.json)\" writes the release state without RELEASE_STATE_TOKEN",
                  f => ["          PROMOTION_PR: ${{ inputs.promotion_pr }}", "          PROMOTION_PR: ${{ inputs.promotion_pr }}\n          RELEASE_STATE_TOKEN: x"])
    assert_caught("publish job must use the release-publish environment",
                  f => ["    environment: release-publish\n", "    environment: release-elsewhere\n"])
  end

  def test_recovery_site_evidence_stays_read_only
    f = "recover-mac-release.yml"
    assert_caught("site-evidence must stay read-only",
                  f => ["          repositories: MeowDisplayWebsite\n          permission-contents: read",
                        "          repositories: MeowDisplayWebsite\n          permission-contents: write"])
    assert_caught("site-evidence must stay read-only",
                  f => ["    environment: website-update\n", "    environment: release-state\n"])
    assert_caught("job site-evidence must run check-environment.sh website-update before using secrets",
                  f => ["        run: scripts/release/check-environment.sh website-update\n", "        run: true\n"])
  end

  def test_finishing_a_release_website_stays_behind_its_gates
    f = "finish-release-website.yml"
    assert_caught("finish must use the release-publish environment",
                  f => ["    environment: release-publish\n", "    environment: release-elsewhere\n"])
    assert_caught("the finish step must pass RELEASE_STATE_TOKEN from the release App token",
                  f => ["          RELEASE_STATE_TOKEN: ${{ steps.state-token.outputs.token }}", "          RELEASE_STATE_TOKEN: x"])
    assert_caught("finish must check release-publish with required reviewers",
                  f => ["        run: scripts/release/check-environment.sh release-publish --require-reviewers\n", "        run: true\n"])
    assert_caught("site-evidence must stay read-only",
                  f => ["          repositories: MeowDisplayWebsite\n          permission-contents: read",
                        "          repositories: MeowDisplayWebsite\n          permission-contents: write"])
    assert_caught("its first step must reject any ref but release/X.Y.Z",
                  f => ["            echo \"::error::Run this from release/X.Y.Z (got $GITHUB_REF)\"\n            exit 1\n          fi\n      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6\n        with:\n          persist-credentials: false\n      - name: Environment is protected",
                        "            echo ok\n          fi\n      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6\n        with:\n          persist-credentials: false\n      - name: Environment is protected"])
  end
end
