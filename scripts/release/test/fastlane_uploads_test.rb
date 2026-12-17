# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "tmpdir"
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

  # Caught by the rules alone, without the digest pin (which catches every code change anyway).
  def assert_caught(text, pattern)
    found = FastlaneUploads.problems(text, pinned: nil)
    assert found.any? { |p| p.match?(pattern) }, "not caught (#{pattern.inspect}); problems: #{found.inspect}"
    assert FastlaneUploads.problems(text).any? { |p| p.include?("differs from the reviewed version") } unless text == FASTFILE
  end

  def test_the_real_fastfile_passes
    assert_equal [], FastlaneUploads.problems(FASTFILE)
    assert_equal [], FastlaneUploads.problems(FASTFILE, pinned: nil)
  end

  def test_any_code_change_needs_a_new_review
    found = FastlaneUploads.problems(FASTFILE.sub("ipa = ENV.fetch(\"IPA\")", "ipa = ENV.fetch(\"IPA\").to_s"))
    assert found.any? { |p| p.match?(/its code differs from the reviewed version .* update FASTFILE_SHAPE_SHA256/) }, found.inspect
  end

  # The bypasses the second review found.
  def test_names_are_read_as_fastlane_resolves_them
    lane = "  lane :extra do\n    ipa = build_app_store_ipa\n    %s\n  end\n"
    {
      "upload_to_testFlight(ipa: ipa, api_key: asc_api_key)" => /upload_to_testFlight is not allowed \(fastlane runs it as upload_to_testflight\)/,
      "upload_to_app_store?(ipa: ipa, submit_for_review: true)" => /upload_to_app_store\? is not allowed/,
      "Pilot(ipa: ipa)" => /Pilot is not allowed/,
      "make_changelog_from_jenkins(fallback_changelog: \"QA\")" => /make_changelog_from_jenkins is not allowed/,
      "lane_context.merge!(FL_CHANGELOG: \"QA\")" => /FL_CHANGELOG is not allowed/,
      "sh(\"bundle\", \"exec\", \"fastlane\", \"pilot\", \"upload\", \"--ipa\", ipa)" => /sh with "bundle exec fastlane pilot/,
      "system(\"true\")" => /system is not allowed/,
      "`true`" => /a backtick command is not allowed/,
      "Open3.capture2(\"true\")" => /Open3 is not allowed/
    }.each do |statement, pattern|
      assert_caught(mutated("\n  # App Store release", "\n#{format(lane, statement)}\n  # App Store release"), pattern)
    end
  end

  def test_the_build_lane_cannot_exit_early_or_rescue
    before = "    check_tailnet(ipa, platform: \"iphoneos\")\n"
    assert_caught(mutated(before, "    next ipa unless tailnet_required?\n#{before}"), /lane build_app_store_ipa: next is not allowed/)
    assert_caught(mutated(before, "    return ipa if ENV[\"QUICK\"]\n#{before}"), /return is not allowed/)
    assert_caught(mutated("    check_export_compliance(ipa)\n    ipa\n  end", "    check_export_compliance(ipa)\n    ipa\n  rescue StandardError\n    ipa\n  end"),
                  /lane build_app_store_ipa: rescue is not allowed/)
    assert_caught(mutated(before, "    begin\n      check_tailnet(ipa, platform: \"iphoneos\")\n    rescue StandardError\n      nil\n    end\n"),
                  /rescue is not allowed/)
    assert_caught(mutated(before, "    x = (check_tailnet(ipa, platform: \"iphoneos\") rescue nil)\n"), /rescue is not allowed/)
  end

  def test_the_checked_ipa_is_the_uploaded_one
    assert_caught(mutated("  lane :release do\n    ipa = build_app_store_ipa\n", "  lane :release do\n    ipa = build_app_store_ipa\n    ipa.sub!(\".ipa\", \"-resigned.ipa\")\n"),
                  /ipa\.sub! is not allowed/)
    assert_caught(mutated("  lane :release do\n    ipa = build_app_store_ipa\n", "  lane :release do\n    ipa = build_app_store_ipa\n    ipa << \"x\"\n"),
                  /ipa << is not allowed/)
    assert_caught(mutated("      api_key:                           asc_api_key,\n",
                          "      api_key:                           (ipa = \"other.ipa\"; asc_api_key),\n"),
                  /api_key must be asc_api_key/)
    assert_caught(mutated("      app_identifier:                    IOS_BUNDLE_ID,\n      ipa:                               ipa,\n      skip_submission:                   true,\n      skip_waiting_for_build_processing: true\n    )\n  end\n\n  # Shared",
                          "      app_identifier:                    ENV[\"OTHER_APP\"],\n      ipa:                               ipa,\n      skip_submission:                   true,\n      skip_waiting_for_build_processing: true\n    )\n  end\n\n  # Shared"),
                  /app_identifier must be IOS_BUNDLE_ID/)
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
      "upload_to_app_store ipa: ipa, api_key: asc_api_key,\n                    submit_for_review: true" => /submit_for_review( must be |: )false/,
      "upload_to_testflight ipa: ipa, skip_submission: true" => /skip_waiting_for_build_processing( must be |: )true/,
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
                  /skip_waiting_for_build_processing( must be |: )true/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("processing: true", "processing: wait?")),
                  /skip_waiting_for_build_processing( must be |: )true/)
    assert_caught(mutated(BETA_OPTIONS, BETA_OPTIONS.sub("      skip_submission:                   true,\n", "")),
                  /must pass skip_submission: true/)
    assert_caught(mutated(RELEASE_OPTIONS, "      submit_for_review:          true,\n"), /submit_for_review( must be |: )false/)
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
    assert_caught(mutated(beta_ipa, beta_ipa.sub("ipa,", "\"x.ipa\",")), /upload_to_testflight ipa must be ipa/)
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

  # Files fastlane loads on its own, outside the pinned Fastfile.
  ROOT = File.expand_path("../../..", __dir__)

  def with_repository(extra = {})
    Dir.mktmpdir do |dir|
      (FastlaneUploads::FASTLANE_FILES.map { |f| "fastlane/#{f}" } + ["Gemfile"]).each do |f|
        FileUtils.mkdir_p(File.join(dir, File.dirname(f)))
        FileUtils.cp(File.join(ROOT, f), File.join(dir, f))
      end
      extra.each do |f, text|
        FileUtils.mkdir_p(File.join(dir, File.dirname(f)))
        File.write(File.join(dir, f), text)
      end
      yield dir
    end
  end

  def test_the_real_repository_passes
    assert_equal [], FastlaneUploads.check(ROOT)
    with_repository { |dir| assert_equal [], FastlaneUploads.repository_problems(dir) }
  end

  def test_files_fastlane_loads_on_its_own_are_refused
    {
      "fastlane/Deliverfile" => "submit_for_review(true)\n",
      "fastlane/Pilotfile" => "changelog(\"QA\")\n",
      "fastlane/actions/upload_to_testflight.rb" => "# replaces the built-in action\n",
      "fastlane/Pluginfile" => "gem \"fastlane-plugin-x\"\n",
      "fastlane/.env" => "PILOT_DISTRIBUTE_ONLY=true\n",
      "fastlane/.env.default" => "DELIVER_SUBMIT_FOR_REVIEW=true\n",
      ".env" => "PILOT_CHANGELOG=QA\n",
      ".env.release" => "x=1\n",
      "Deliverfile" => "submit_for_review(true)\n",
      ".fastlane/Deliverfile" => "submit_for_review(true)\n"
    }.each do |file, text|
      with_repository(file => text) do |dir|
        found = FastlaneUploads.repository_problems(dir)
        assert found.any? { |p| p.start_with?(file.split("/").first(file.start_with?("fastlane/") ? 2 : 1).join("/")) }, "#{file}: #{found.inspect}"
      end
    end
  end

  # Appfile and Matchfile are Ruby that fastlane evaluates when an action reads its options, after the
  # helper's run-time checks (the third review set PILOT_CHANGELOG this way).
  def test_appfile_and_matchfile_are_pinned
    appfile = File.read(File.join(ROOT, "fastlane/Appfile"))
    matchfile = File.read(File.join(ROOT, "fastlane/Matchfile"))
    {
      "fastlane/Appfile" => appfile + "for_lane(:upload_verified_ipa) do\n  ENV[\"PILOT_CHANGELOG\"] = \"QA\"\nend\n",
      "fastlane/Matchfile" => matchfile + "ENV[\"DELIVER_SUBMIT_FOR_REVIEW\"] = \"true\"\n"
    }.each do |file, text|
      with_repository(file => text) do |dir|
        assert_match(/#{file}: its code differs from the reviewed version/, FastlaneUploads.repository_problems(dir).join("\n"))
      end
    end
    with_repository("fastlane/Appfile" => "# a comment\n#{appfile}") { |dir| assert_equal [], FastlaneUploads.repository_problems(dir) }
    with_repository do |dir|
      File.delete(File.join(dir, "fastlane/Matchfile"))
      assert_match(%r{fastlane/Matchfile: missing}, FastlaneUploads.repository_problems(dir).join("\n"))
    end
  end

  # Replaces a singleton method for the block (minitest/mock is not bundled with every Ruby).
  def replacing(object, name, body)
    original = object.method(name)
    object.define_singleton_method(name, &body)
    yield
  ensure
    object.define_singleton_method(name, original)
  end

  def test_names_are_compared_case_insensitively
    base = (FastlaneUploads::FASTLANE_FILES.map { |f| "fastlane/#{f}" } + ["Gemfile"])
    {
      "Fastlane/actions/upload_to_testflight.rb" => %r{Fastlane/actions: not a reviewed},
      "FASTLANE/Deliverfile" => %r{FASTLANE/Deliverfile: not a reviewed},
      "fastlane/deliverfile" => %r{fastlane/deliverfile: not a reviewed},
      "fastlane/fastfile" => %r{fastlane/fastfile: not a reviewed},
      "DELIVERFILE" => /DELIVERFILE: fastlane may load it/,
      ".ENV" => /\.ENV: fastlane may load it/,
      ".Fastlane/Deliverfile" => /\.Fastlane: fastlane may load it/
    }.each do |file, pattern|
      replacing(FastlaneUploads, :repository_files, ->(_root) { base + [file] }) do
        with_repository { |dir| assert_match(pattern, FastlaneUploads.repository_problems(dir).join("\n"), file) }
      end
    end
  end

  # Fourth review, B1: a second fastlane folder, read by a run from another working directory.
  def test_fastlane_configuration_elsewhere_is_refused
    ["scripts/release/fastlane/Fastfile", "scripts/release/Fastfile", "tools/.fastlane/Appfile",
     "AndroidReceiver/FastLane/Pluginfile", "docs/Deliverfile", "scripts/fastlane/actions/pilot.rb"].each do |file|
      with_repository(file => "lane(:x) { }\n") do |dir|
        assert_match(/#{Regexp.escape(file)}: fastlane configuration outside fastlane\//, FastlaneUploads.repository_problems(dir).join("\n"))
      end
    end
    with_repository("docs/.env.example" => "X=1\n", "docs/fastlane.md" => "notes\n") do |dir|
      assert_equal [], FastlaneUploads.repository_problems(dir)
    end
  end

  def test_what_fastlane_writes_is_allowed
    with_repository("fastlane/README.md" => "generated\n", "fastlane/report.xml" => "<x/>\n") do |dir|
      assert_equal [], FastlaneUploads.repository_problems(dir)
    end
  end

  def test_a_copy_without_git_is_read_from_the_folder
    with_repository("fastlane/Pilotfile" => "changelog(\"QA\")\n") do |dir|
      replacing(IO, :popen, ->(*) { raise Errno::ENOENT, "git" }) do
        assert_match(%r{fastlane/Pilotfile}, FastlaneUploads.repository_problems(dir).join("\n"))
      end
    end
  end

  def test_the_gemfile_loads_fastlane_alone
    with_repository("Gemfile" => "source \"https://rubygems.org\"\n\ngem \"fastlane\"\neval_gemfile(\"fastlane/Pluginfile\")\n") do |dir|
      assert_match(/Gemfile: must load fastlane alone/, FastlaneUploads.repository_problems(dir).join("\n"))
    end
  end

  def test_an_unparsable_fastfile_is_refused
    assert_equal ["Fastfile: Ruby can't parse it"], FastlaneUploads.problems(FASTFILE + "\nlane :broken do\n")
  end
end
