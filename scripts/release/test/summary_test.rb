# frozen_string_literal: true

require_relative "test_helper"

# The release-readiness report must never call a release "ready to publish"
# when part of it is already public and the coordinated publication never
# ran (an App Store version released by hand, as iPhone and iPad 2.2.1 was):
# `release-publish` would then publish only the rest, the staged Mac build.
class SummaryTest < Minitest::Test
  include ReleaseTestHelpers
  include MeowRelease

  SHA = "d" * 40

  # A Mac and iOS release with Android left out, like 2.2.x.
  def mac_ios_state(mode: "manual-final-approval")
    state = ReleaseState.fresh(version: "2.2.1", mode: mode, required_platforms: %w[mac ios],
                               excluded_platforms: %w[android], now: NOW)
    state.begin_candidate(SHA, run_id: 1, now: NOW)
    %w[built signed uploaded approved].each do |stage|
      state.advance("mac", stage, sha: SHA, now: NOW, build: "2.2.1",
                                  artifacts: [{ "name" => "MeowDisplay.dmg", "sha256" => "1" * 64 }])
    end
    %w[built signed uploaded submitted in_review].each { |stage| state.advance("ios", stage, sha: SHA, now: NOW, build: 1) }
    state
  end

  def approve_ios(state)
    state.advance("ios", "approved", sha: SHA, now: NOW, storeState: "PENDING_DEVELOPER_RELEASE")
  end

  # What the monitor records when App Store Connect shows the version live
  # although publication never started.
  def ios_released_by_hand(state)
    state.advance("ios", "published", sha: SHA, now: NOW, storeState: "READY_FOR_DISTRIBUTION", listingVersion: "2.2.1")
  end

  def render(state)
    Summary.render(state, branch_head: SHA)
  end

  # MARK: - Ordinary coordinated release

  def test_a_coordinated_release_with_every_platform_approved_is_ready_to_publish
    state = mac_ios_state
    approve_ios(state)

    text = render(state)
    assert_includes text, "**Ready to publish.** Waiting for your approval of the `release-publish` environment."
    refute_match(/already public/, text)
  end

  def test_a_coordinated_auto_publish_release_still_says_it_starts_automatically
    state = mac_ios_state(mode: "auto-publish-after-approval")
    approve_ios(state)

    assert_includes render(state), "**Ready to publish.** Publication starts automatically (auto-publish-after-approval)."
  end

  def test_a_coordinated_release_mid_publication_is_not_reported_as_released_outside_it
    state = mac_ios_state
    approve_ios(state)
    state.set_publication("in-progress", now: NOW, sha: SHA, startedAt: NOW.iso8601)
    state.advance("mac", "published", sha: SHA, now: NOW, releaseUrl: "https://example.invalid/v2.2.1")
    state.advance("ios", "published", sha: SHA, now: NOW, storeState: "RELEASE_REQUESTED")

    text = render(state)
    assert_match(/Publication gate: blocked/, text)
    assert_match(/publication is in-progress/, text)
    refute_match(/outside the coordinated publication/, text)
  end

  def test_a_finished_publication_reads_published
    state = mac_ios_state
    approve_ios(state)
    state.set_publication("in-progress", now: NOW, sha: SHA, startedAt: NOW.iso8601)
    state.advance("mac", "published", sha: SHA, now: NOW, releaseUrl: "https://example.invalid/v2.2.1")
    state.advance("ios", "published", sha: SHA, now: NOW, storeState: "RELEASE_REQUESTED")
    state.set_publication("published", now: NOW, finishedAt: NOW.iso8601)

    text = render(state)
    assert_match(/\*\*Published\.\*\*/, text)
    refute_match(/Ready to publish|outside the coordinated publication/, text)
  end

  # MARK: - Platform-only release (part of it public before publication)

  def test_ios_released_by_hand_is_not_reported_ready_and_names_what_publication_would_add
    state = mac_ios_state
    ios_released_by_hand(state)

    text = render(state)
    refute_match(/Ready to publish/, text)
    assert_includes text, "**Not ready to publish: iPhone and iPad is already public outside the coordinated " \
                          "publication**, which has not run."
    assert_includes text, "would publish only what is left: Mac (MeowDisplay + Receiver) 2.2.1"
    assert_includes text, "if this release was meant for iPhone and iPad only, don't run it."
    assert_match(/\| iPhone and iPad \| Published \|/, text)
    assert_match(/\| Mac \(MeowDisplay \+ Receiver\) \| Approved \/ ready \|/, text)
  end

  def test_the_report_changes_words_only_and_the_publication_safeguards_stay_as_they_were
    state = mac_ios_state
    ios_released_by_hand(state)
    before = state.to_json

    render(state)
    assert_equal before, state.to_json, "rendering never writes the record"
    assert_equal "not-started", state.publication_stage
    assert_equal "approved", state.stage("mac")
    # The gate is unchanged: starting publication still needs the protected
    # release-publish environment (manual mode) and publishes Mac only when
    # an operator deliberately runs it.
    assert_empty state.publication_blockers(branch_head: SHA)
  end

  def test_auto_publish_mode_warns_that_the_monitor_would_start_the_mac_publication
    state = mac_ios_state(mode: "auto-publish-after-approval")
    ios_released_by_hand(state)

    text = render(state)
    refute_match(/Ready to publish/, text)
    assert_includes text, "In auto-publish-after-approval mode the release monitor starts that publication by itself."
  end

  def test_a_blocked_release_still_lists_its_blockers_and_notes_what_is_already_public
    state = ReleaseState.fresh(version: "2.2.1", mode: "manual-final-approval", required_platforms: %w[mac ios],
                               excluded_platforms: %w[android], now: NOW)
    state.begin_candidate(SHA, run_id: 1, now: NOW)
    %w[built signed uploaded].each { |stage| state.advance("mac", stage, sha: SHA, now: NOW, build: "2.2.1") }
    %w[built signed uploaded submitted].each { |stage| state.advance("ios", stage, sha: SHA, now: NOW, build: 1) }
    ios_released_by_hand(state)

    text = render(state)
    assert_match(/Publication gate: blocked/, text)
    assert_match(/- mac: uploaded to distribution service/, text)
    assert_includes text, "- Already public outside the coordinated publication: iPhone and iPad"
    refute_match(/Ready to publish/, text)
  end
end
