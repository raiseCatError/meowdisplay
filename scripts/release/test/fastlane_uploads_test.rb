# frozen_string_literal: true

require_relative "test_helper"
load File.expand_path("../check-fastlane-uploads.rb", __dir__)

# check-fastlane-uploads.rb: no fastlane upload may answer export compliance, distribute or submit.
class FastlaneUploadsTest < Minitest::Test
  FASTFILE = File.read(File.expand_path("../../../fastlane/Fastfile", __dir__), encoding: "UTF-8")
  VERIFIED_UPLOAD = "    check_export_compliance(ipa)\n    upload_to_testflight(\n"
  BETA_OPTIONS = "      skip_submission:                   true,\n      skip_waiting_for_build_processing: true\n    )\n  end\n\n  # App Store release"
  RELEASE_OPTIONS = "      submit_for_review:          false,\n"

  def mutated(from, to)
    assert_equal 1, FASTFILE.scan(from).size, "the Fastfile no longer has exactly one #{from.inspect}"
    FASTFILE.sub(from) { to }
  end

  def assert_caught(text, pattern)
    found = FastlaneUploads.problems(text)
    assert found.any? { |p| p.match?(pattern) }, "not caught (#{pattern.inspect}); problems: #{found.inspect}"
  end

  def test_the_real_fastfile_passes
    assert_equal [], FastlaneUploads.problems(FASTFILE)
  end

  # The bypasses an independent review found in the first (text-based) check.
  def test_a_double_splat_cannot_override_an_option
    assert_caught(mutated(RELEASE_OPTIONS, "#{RELEASE_OPTIONS}      **{ submit_for_review: true },\n"), /no \*\* or computed keys/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("true\n    )", "true,\n      **overrides\n    )")),
                  /no \*\* or computed keys/)
  end

  def test_an_inline_comment_cannot_hide_an_option
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("true\n    )", "true, # don't wait\n      changelog: \"QA\"\n    )")),
                  /upload_to_testflight must not pass changelog/)
  end

  def test_calls_without_parentheses_and_aliases_are_caught
    lane = "  lane :extra do\n    ipa = build_app_store_ipa\n    %s\n  end\n\n  # App Store release"
    {
      "pilot ipa: ipa, api_key: asc_api_key" => /pilot is not allowed/,
      "testflight(ipa: ipa)" => /testflight is not allowed/,
      "deliver(ipa: ipa)" => /deliver is not allowed/,
      "appstore ipa: ipa" => /appstore is not allowed/,
      "upload_to_app_store ipa: ipa, api_key: asc_api_key,\n                    submit_for_review: true" => /must pass submit_for_review: false/,
      "upload_to_testflight ipa: ipa, skip_submission: true" => /must pass skip_waiting_for_build_processing: true/,
      "other_action.upload_to_testflight(ipa: ipa)" => /upload_to_testflight is not allowed/,
      "send(:pilot, ipa: ipa)" => /send is not allowed/,
      "public_send(\"upload_to_app_store\", ipa: ipa)" => /public_send is not allowed/,
      "run_action(:upload_to_testflight)" => /run_action is not allowed/,
      "Fastlane::Actions::UploadToTestflightAction.run(ipa: ipa)" => /UploadToTestflightAction is not allowed/,
      "Spaceship::ConnectAPI.patch_builds(build_id: 1, attributes: {})" => /Spaceship is not allowed/,
      "changelog_from_git_commits" => /changelog_from_git_commits is not allowed/,
      "lane_context[SharedValues::FL_CHANGELOG] = \"x\"" => /FL_CHANGELOG is not allowed/,
      "ENV[\"PILOT_DISTRIBUTE_ONLY\"] = \"true\"" => /PILOT_DISTRIBUTE_ONLY/,
      "ENV[\"DELIVER_SUBMIT_FOR_REVIEW\"] = \"true\"" => /DELIVER_SUBMIT_FOR_REVIEW/,
      "sh(\"bundle exec fastlane pilot upload\")" => /fastlane pilot/,
      "sh(\"xcrun altool --upload-app -f x.ipa\")" => /altool/,
      "import_from_git(url: \"https://example.invalid/Fastfile\")" => /import_from_git is not allowed/,
      "eval(File.read(\"x\"))" => /eval is not allowed/
    }.each do |statement, pattern|
      assert_caught(mutated("\n  # App Store release", "\n" + format(lane, statement)), pattern)
    end
  end

  def test_require_is_limited_to_shellwords
    assert_caught(mutated("require \"shellwords\"\n", "require \"shellwords\"\nrequire \"./more_lanes\"\n"), /require "\.\/more_lanes"/)
    assert_caught(mutated("require \"shellwords\"\n", "require \"shellwords\"\nload \"more_lanes.rb\"\n"), /load is not allowed/)
  end

  def test_options_that_could_wait_distribute_answer_or_submit_are_refused
    %w[uses_non_exempt_encryption:\ false uses_non_exempt_encryption:\ true changelog:\ "x" distribute_external:\ true
       groups:\ ["QA"] distribute_only:\ true update_build_info_on_upload:\ true localized_build_info:\ {}].each do |option|
      assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("true\n    )", "true,\n      #{option}\n    )")),
                    /upload_to_testflight must not pass #{option.split(':').first}/)
    end
    assert_caught(mutated(RELEASE_OPTIONS, "#{RELEASE_OPTIONS}      submission_information: { export_compliance_uses_encryption: false },\n"),
                  /upload_to_app_store must not pass submission_information/)
  end

  def test_the_required_literals
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("processing: true", "processing: false")),
                  /must pass skip_waiting_for_build_processing: true/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("processing: true", "processing: wait?")),
                  /must pass skip_waiting_for_build_processing: true/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("      skip_submission:                   true,\n", "")),
                  /must pass skip_submission: true/)
    assert_caught(mutated(RELEASE_OPTIONS, "      submit_for_review:          true,\n"), /must pass submit_for_review: false/)
    assert_caught(mutated(RELEASE_OPTIONS, "#{RELEASE_OPTIONS}      submit_for_review:          true,\n"), /passes submit_for_review twice/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("      skip_submission:", "      \"skip_submission\":")), /literal option names/)
  end

  def test_the_ipa_is_checked_first
    assert_caught(mutated(VERIFIED_UPLOAD, "    upload_to_testflight(\n"), /lane upload_verified_ipa: upload_to_testflight must come after/)
    assert_caught(mutated(VERIFIED_UPLOAD, "    # check_export_compliance(ipa)\n    upload_to_testflight(\n"), /must come after/)
    assert_caught(mutated(VERIFIED_UPLOAD, "    check_export_compliance(ipa) if false\n    upload_to_testflight(\n"), /must come after/)
    assert_caught(mutated(VERIFIED_UPLOAD, "    check_export_compliance(ipa)\n    ipa = ENV.fetch(\"OTHER\")\n    upload_to_testflight(\n"),
                  /must come after/)
    assert_caught(mutated(VERIFIED_UPLOAD, "    check_export_compliance(other)\n    upload_to_testflight(\n"), /must come after/)
    assert_caught(mutated("    ipa = build_app_store_ipa\n    upload_to_testflight(", "    ipa = ENV.fetch(\"IPA\") # check_export_compliance(ipa)\n    upload_to_testflight("),
                  /lane beta: upload_to_testflight must come after/)
    beta_ipa = "      ipa:                               ipa,\n#{BETA_OPTIONS}"
    assert_caught(mutated(beta_ipa, beta_ipa.sub("ipa,", "\"x.ipa\",")), /must upload the checked IPA/)
  end

  def test_uploads_must_be_lane_statements
    assert_caught(mutated(VERIFIED_UPLOAD, "    check_export_compliance(ipa)\n    if true\n      upload_to_testflight(api_key: asc_api_key, ipa: ipa, skip_submission: true, skip_waiting_for_build_processing: true)\n    end\n    upload_to_testflight(\n"),
                  /must be a statement of a lane/)
    assert_caught(FASTFILE + "\nupload_to_testflight(ipa: \"x.ipa\", skip_submission: true, skip_waiting_for_build_processing: true)\n",
                  /must be a statement of a lane/)
  end

  def test_the_build_lane_checks_its_ipa
    assert_caught(mutated("    check_tailnet(ipa, platform: \"iphoneos\")\n    check_export_compliance(ipa)\n", "    check_tailnet(ipa, platform: \"iphoneos\")\n"),
                  /lane build_app_store_ipa: must end with check_export_compliance/)
    assert_caught(mutated("    check_export_compliance(ipa)\n    ipa\n  end", "    check_export_compliance(ipa)\n    ipa = \"other.ipa\"\n    ipa\n  end"),
                  /lane build_app_store_ipa: must end with/)
  end

  def test_the_helper_is_the_reviewed_one
    assert_caught(mutated("    python3 scripts/ci/export_compliance.py ipa", "    # python3 scripts/ci/export_compliance.py ipa"), /differs from the reviewed helper/)
    assert_caught(mutated("    python3 scripts/ci/export_compliance.py ipa", "    true || python3 scripts/ci/export_compliance.py ipa"), /differs/)
    assert_caught(mutated("  unless overrides.empty?\n", "  unless true\n"), /differs/)
    assert_caught(mutated("def check_export_compliance(ipa)", "def check_export_compliance(ipa)\n  return"), /differs/)
    assert_caught(mutated("def check_export_compliance(ipa)", "def other_check(ipa)"), /must be defined once \(found 0\)/)
    assert_caught(FASTFILE + "\ndef check_export_compliance(ipa)\nend\n", /must be defined once \(found 2\)/)
  end

  def test_a_comment_change_in_the_helper_is_fine
    text = mutated("# Export compliance (scripts/ci/export_compliance.py)", "# Export compliance, reworded (scripts/ci/export_compliance.py)")
    assert_equal [], FastlaneUploads.problems(text)
  end

  def test_an_unparsable_fastfile_is_refused
    assert_equal ["Fastfile: Ruby can't parse it"], FastlaneUploads.problems(FASTFILE + "\nlane :broken do\n")
  end
end
