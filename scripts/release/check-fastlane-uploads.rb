#!/usr/bin/env ruby
# frozen_string_literal: true

# Static checks of fastlane/Fastfile's App Store Connect uploads, on Ruby's own parse tree (Ripper),
# so comments, calls without parentheses, splats and aliases can't hide anything. No upload may
# answer the export compliance questions, distribute or submit on its own:
#
# - pilot (upload_to_testflight) answers "no non-exempt encryption" (its default) for a build without
#   the Info.plist keys whenever it reaches distribution: when it waits for processing, has a
#   changelog (an option, PILOT_CHANGELOG or a FL_CHANGELOG lane value) or distributes only;
# - deliver (upload_to_app_store) answers from submission_information and submits with
#   submit_for_review;
# - both read PILOT_*/DELIVER_* variables for options a call doesn't pass.
#
# So the Fastfile may upload only with upload_to_testflight or upload_to_app_store, called as
# statements of a lane, with literal options from a short list (skip_waiting_for_build_processing:
# true and skip_submission: true; submit_for_review: false), the IPA in the local `ipa`, after
# check_export_compliance(ipa) or `ipa = build_app_store_ipa` (whose lane checks it) with no new
# value for `ipa` in between. check_export_compliance must be exactly the reviewed helper below (it
# refuses PILOT_*/DELIVER_* variables and runs scripts/ci/export_compliance.py on the IPA). Nothing
# else may name the upload actions, their aliases or classes, Spaceship, the changelog lane value,
# PILOT_/DELIVER_ variables, altool or the Transporter, or load code from elsewhere.
#
# Usage: check-fastlane-uploads.rb [Fastfile]   (exit 1 with every problem listed)

require "ripper"

module FastlaneUploads
  UPLOADS = {
    "upload_to_testflight" => {
      allowed: %w[api_key app_identifier ipa skip_submission skip_waiting_for_build_processing],
      literal: { "skip_waiting_for_build_processing" => "true", "skip_submission" => "true" }
    },
    "upload_to_app_store" => {
      allowed: %w[api_key app_identifier ipa skip_metadata skip_screenshots submit_for_review run_precheck_before_submit],
      literal: { "submit_for_review" => "false" }
    }
  }.freeze
  # Other names for the upload actions, actions that set a changelog, and ways to call by name.
  FORBIDDEN_CALLS = %w[pilot testflight deliver appstore upload_to_testflight upload_to_app_store
                       changelog_from_git_commits set_changelog other_action run_action
                       send public_send __send__ method eval instance_eval class_eval instance_exec
                       define_method import import_from_git load require_relative autoload].freeze
  FORBIDDEN_CONSTANTS = /\A(Spaceship|Pilot|Deliver|UploadToTestflightAction|UploadToAppStoreAction|
                           PilotAction|DeliverAction|TestflightAction|AppstoreAction|FL_CHANGELOG)\z/x
  FORBIDDEN_TEXT = /\A(PILOT|DELIVER)_|FL_CHANGELOG|\baltool\b|iTMSTransporter|
                    \bfastlane\s+(run\s+)?(pilot|deliver|upload_to_testflight|upload_to_app_store|testflight|appstore)\b/x
  ALLOWED_REQUIRES = %w[shellwords].freeze
  CHECK = "check_export_compliance"
  BUILD = "build_app_store_ipa"

  # The reviewed helper. Its parse tree, positions and comments aside, must match exactly.
  HELPER = <<~'RUBY'
    def check_export_compliance(ipa)
      overrides = ENV.keys.grep(/\A(PILOT|DELIVER)_/).sort
      unless overrides.empty?
        UI.user_error!("#{overrides.join(', ')} set: fastlane could answer export compliance or submit on its own")
      end

      sh(<<~BASH)
        set -euo pipefail
        cd "$(git rev-parse --show-toplevel)"
        python3 scripts/ci/export_compliance.py ipa #{ipa.shellescape}
      BASH
    end
  RUBY

  module_function

  # The tree without source positions ([line, column] pairs).
  def shape(node)
    return node unless node.is_a?(Array)
    return nil if node.size == 2 && node.all?(Integer)

    node.map { |n| shape(n) }
  end

  def each_node(node, &block)
    return unless node.is_a?(Array)

    yield node if node.first.is_a?(Symbol)
    node.each { |n| each_node(n, &block) }
  end

  def ident(node) = node.is_a?(Array) && %i[@ident @const].include?(node[0]) ? node[1] : nil

  # [name, args, receiver?] of a method call node, or nil.
  def call(node)
    case node&.first
    when :vcall, :fcall then [ident(node[1]), nil, false]
    when :command then [ident(node[1]), node[2], false]
    when :method_add_arg
      name, _, recv = call(node[1])
      name && [name, node[2], recv]
    when :call then [ident(node[3]), nil, true]
    when :command_call then [ident(node[3]), node[4], true]
    end
  end

  def args_list(args)
    args = args[1] if args&.first == :arg_paren
    return [[], false] if args.nil?
    return [args[1], args[2]] if args.first == :args_add_block

    [args, false]
  end

  def literal(node)
    node.is_a?(Array) && node[0] == :var_ref && node[1][0] == :@kw ? node[1][1] : nil
  end

  def local?(node, name) = node.is_a?(Array) && node[0] == :var_ref && node[1] == [:@ident, name, node[1][2]]

  # The statements of a lane's do-block, or nil.
  def lane(node)
    return nil unless node&.first == :method_add_block && node[2]&.first == :do_block

    name, args, recv = call(node[1])
    return nil if recv || !%w[lane private_lane].include?(name)

    list, = args_list(args)
    sym = list.first
    lane_name = sym&.first == :symbol_literal ? ident(sym[1][1]) : nil
    body = node[2][2]
    body = body[1] if body&.first == :bodystmt
    [lane_name, body || []]
  end

  def upload_problems(where, name, args)
    rule = UPLOADS.fetch(name)
    list, block = args_list(args)
    hash = list.size == 1 && list[0].first == :bare_assoc_hash ? list[0][1] : nil
    return ["#{where}: #{name} must take only keyword options (no positional, splat or block arguments)"] if hash.nil? || block

    problems = []
    seen = {}
    hash.each do |pair|
      key = pair[0] == :assoc_new && pair[1][0] == :@label ? pair[1][1].delete_suffix(":") : nil
      if key.nil?
        problems << "#{where}: #{name} must take only literal option names (no ** or computed keys)"
        next
      end
      problems << "#{where}: #{name} passes #{key} twice" if seen.key?(key)
      seen[key] = pair[2]
      problems << "#{where}: #{name} must not pass #{key}" unless rule[:allowed].include?(key)
    end
    rule[:literal].each do |key, value|
      problems << "#{where}: #{name} must pass #{key}: #{value}" unless literal(seen[key]) == value
    end
    problems << "#{where}: #{name} must upload the checked IPA (ipa: ipa)" unless local?(seen["ipa"], "ipa")
    problems
  end

  def assigns_ipa?(stmt)
    each_node(stmt) do |n|
      return true if %i[var_field].include?(n[0]) && ident(n[1]) == "ipa"
    end
    false
  end

  # Problems with one node outside the reviewed helper.
  def node_problems(node, allowed)
    name, args, recv = call(node)
    found = []
    # An fcall is the name of a method_add_arg or method_add_block, judged there.
    if name && node.first != :fcall
      if UPLOADS.key?(name) && !recv && %i[method_add_arg command].include?(node.first)
        found << "Fastfile: #{name} must be a statement of a lane" unless allowed[node]
      elsif FORBIDDEN_CALLS.include?(name)
        found << "Fastfile: #{name} is not allowed (store uploads go through the checked lanes only)"
      elsif name == "require" && !recv
        lib = args_list(args)[0].first&.dig(1, 1, 1)
        found << "Fastfile: require #{lib.inspect} is not allowed" unless ALLOWED_REQUIRES.include?(lib)
      end
    end
    case node.first
    when :@const
      found << "Fastfile: #{node[1]} is not allowed" if node[1].match?(FORBIDDEN_CONSTANTS)
    when :@tstring_content
      found << "Fastfile: the text #{node[1].strip.inspect} is not allowed" if node[1].match?(FORBIDDEN_TEXT)
    when :symbol
      found << "Fastfile: the symbol :#{ident(node[1])} is not allowed" if FORBIDDEN_CALLS.include?(ident(node[1]))
    end
    found
  end

  def problems(text)
    tree = Ripper.sexp(text)
    return ["Fastfile: Ruby can't parse it"] if tree.nil?

    problems = []
    allowed = {}.compare_by_identity
    helpers = []
    checked_lanes = []

    each_node(tree) do |node|
      if node.first == :def && ident(node[1]) == CHECK
        helpers << node
      elsif (name_body = lane(node))
        lane_name, body = name_body
        checked = false
        body.each do |stmt|
          name, args, recv = call(stmt)
          if !recv && name == CHECK && args_list(args)[0].size == 1 && local?(args_list(args)[0][0], "ipa")
            checked = true
          elsif stmt.first == :assign && ident(stmt[1][1]) == "ipa" && call(stmt[2])&.first == BUILD && !call(stmt[2])[2]
            checked = true
          elsif !recv && UPLOADS.key?(name)
            allowed[stmt] = true
            where = "Fastfile lane #{lane_name}"
            problems.concat(upload_problems(where, name, args))
            problems << "#{where}: #{name} must come after #{CHECK}(ipa) or ipa = #{BUILD}" unless checked
          elsif assigns_ipa?(stmt)
            checked = false
          end
        end
        if lane_name == BUILD
          last = body.last
          checked_lanes << BUILD if checked && local?(last, "ipa")
        end
      end
    end

    problems << "Fastfile: #{CHECK} must be defined once (found #{helpers.size})" unless helpers.size == 1
    if helpers.size == 1 && shape(helpers[0]) != shape(Ripper.sexp(HELPER)[1][0])
      problems << "Fastfile: #{CHECK} differs from the reviewed helper in #{__FILE__}"
    end
    unless checked_lanes.include?(BUILD)
      problems << "Fastfile lane #{BUILD}: must end with #{CHECK}(ipa) and then return ipa, with no new value for ipa"
    end

    helper_nodes = {}.compare_by_identity
    helpers.each { |h| each_node(h) { |n| helper_nodes[n] = true } }
    each_node(tree) do |node|
      next if helper_nodes[node]

      problems.concat(node_problems(node, allowed))
    end
    problems.uniq
  end
end

if $PROGRAM_NAME == __FILE__
  path = ARGV[0] || File.expand_path("../../fastlane/Fastfile", __dir__)
  found = FastlaneUploads.problems(File.read(path, encoding: "UTF-8"))
  found.each { |p| warn "::error::#{p}" }
  abort("#{found.size} problem(s) in #{path}") unless found.empty?
  puts "fastlane uploads check the IPA's export compliance keys and never answer, distribute or submit (#{path})"
end
