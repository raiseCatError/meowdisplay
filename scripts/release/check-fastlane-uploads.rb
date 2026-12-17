#!/usr/bin/env ruby
# frozen_string_literal: true

# Static checks of fastlane/Fastfile's App Store Connect uploads. No upload may answer the export
# compliance questions, wait for processing, distribute or submit on its own:
#
# - pilot (upload_to_testflight) answers "no non-exempt encryption" (its default) for a build without
#   the Info.plist keys when it reaches distribution: when it waits for processing, has a changelog
#   (an option, PILOT_CHANGELOG or the FL_CHANGELOG lane value) or distributes only;
# - deliver (upload_to_app_store) answers from submission_information and submits with
#   submit_for_review;
# - both read PILOT_*/DELIVER_* variables for options a call doesn't pass.
#
# Two layers, both on Ruby's parse tree (Ripper), so comments and layout don't matter:
#
# 1. The Fastfile's code is pinned: the SHA-256 of its parse tree (positions and comments left out)
#    must be FASTFILE_SHAPE_SHA256. Any code change fails here until someone re-reviews the upload
#    paths against the rules below and updates the digest in the same change.
# 2. Rules that explain the pin and keep holding for the next reviewed version: uploads only with
#    upload_to_testflight (skip_submission: true, skip_waiting_for_build_processing: true) or
#    upload_to_app_store (submit_for_review: false), spelled exactly so, as statements of a lane, with
#    options from a short list and reviewed values, the IPA in the local `ipa`, after
#    check_export_compliance(ipa) or `ipa = build_app_store_ipa` (whose lane must end by checking and
#    returning it) with `ipa` unchanged in between; no early exits or rescue in lanes; the helper
#    exactly as reviewed here; and nothing else that names the upload actions (as fastlane resolves
#    names), calls by name, runs commands outside `sh`, touches Spaceship or a changelog, or sets
#    PILOT_/DELIVER_ variables.
#
# 3. Nothing else fastlane loads on its own changes the uploads: fastlane/ holds only the reviewed files
#    (no Deliverfile, which upload_to_app_store reads, no Pilotfile, actions/ folder that could replace
#    an action, Pluginfile or .env files), Appfile and Matchfile (Ruby, evaluated as actions read
#    their options) are pinned like the Fastfile, the repository root and .fastlane/ hold none of
#    those either (names compared case-insensitively), and the Gemfile loads fastlane alone.
#    Workflows run only the reviewed lanes (scripts/release/check-release-workflows.rb).
#
# Usage: check-fastlane-uploads.rb [repository root]   (exit 1 with every problem listed)

require "digest"
require "ripper"

module FastlaneUploads
  # The parse-tree digest of the reviewed Fastfile. Update it only after re-reviewing the upload paths.
  FASTFILE_SHAPE_SHA256 = "7b60501f144a1048e298b7e48f2a368314021296e7cbd3b9f0281ed4811e7541"

  API_KEYS = ["asc_api_key", "lane_context[SharedValues::APP_STORE_CONNECT_API_KEY]"].freeze
  UPLOADS = {
    "upload_to_testflight" => {
      values: { "api_key" => API_KEYS, "app_identifier" => ["IOS_BUNDLE_ID"], "ipa" => ["ipa"],
                "skip_submission" => ["true"], "skip_waiting_for_build_processing" => ["true"] },
      required: %w[ipa skip_submission skip_waiting_for_build_processing]
    },
    "upload_to_app_store" => {
      values: { "api_key" => API_KEYS, "app_identifier" => ["IOS_BUNDLE_ID"], "ipa" => ["ipa"],
                "skip_metadata" => ["true"], "skip_screenshots" => ["true"], "submit_for_review" => ["false"],
                "run_precheck_before_submit" => ["false"] },
      required: %w[ipa submit_for_review]
    }
  }.freeze
  # Other names for the upload actions, calls by name or that run commands outside `sh`, loading code.
  FORBIDDEN_CALLS = %w[pilot testflight deliver appstore other_action run_action
                       send public_send __send__ method eval instance_eval class_eval module_eval instance_exec
                       define_method import import_from_git load require_relative autoload
                       system exec spawn fork popen popen2 popen2e popen3 capture2 capture2e capture3
                       throw catch exit exit! abort].freeze
  FORBIDDEN_NODES = { next: "next", return: "return", return0: "return", break: "break", redo: "redo",
                      retry: "retry", rescue: "rescue", rescue_mod: "rescue", ensure: "ensure",
                      xstring_literal: "a backtick command" }.freeze
  FORBIDDEN_CONSTANTS = /\A(Spaceship|Pilot|Deliver|Open3|PTY|Process|Kernel|UploadToTestflightAction|
                           UploadToAppStoreAction|PilotAction|DeliverAction|TestflightAction|AppstoreAction|
                           FL_CHANGELOG)\z/x
  FORBIDDEN_TEXT = /\A(PILOT|DELIVER)_|FL_CHANGELOG|\baltool\b|iTMSTransporter|
                    \bfastlane\s+(run\s+)?(pilot|deliver|upload_to_testflight|upload_to_app_store|testflight|appstore)\b/xi
  ALLOWED_REQUIRES = %w[shellwords].freeze
  # The files fastlane/ may hold: the reviewed ones, documents, and what fastlane writes there and never
  # reads back (git-ignored, but listed for a copy that isn't a checkout). Names fastlane would also
  # read from the root or .fastlane/. Both compared case-insensitively, as on a default macOS volume.
  FASTLANE_FILES = %w[Appfile Fastfile Matchfile APP_REVIEW.md APP_STORE_LISTING.md PLAY_STORE_LISTING.md].freeze
  FASTLANE_OUTPUTS = %w[README.md report.xml Preview.html screenshots test_output].freeze
  CONFIG_FILES = /\A(Deliverfile|Pilotfile|Pluginfile|Fastfile|Appfile|Matchfile|Gymfile|Scanfile|Snapfile|Precheckfile|
                   Screengrabfile|Supplyfile|\.env.*|actions|\.fastlane|fastlane)\z/xi
  # Appfile and Matchfile are Ruby too, evaluated when an action reads its options (after the
  # helper's run-time checks): their parse trees are pinned like the Fastfile's.
  CONFIG_SHAPE_SHA256 = {
    "Appfile" => "d09becd1869a3fef17833bcc9a105cd237ec7a1bf668174542c9a91c46fec71a",
    "Matchfile" => "637849b412f6fe2d1218c896acc7aec9b020f147a69324bc231dc42da875e124"
  }.freeze
  CHECK = "check_export_compliance"
  BUILD = "build_app_store_ipa"

  # The reviewed helper. Its parse tree, positions and comments aside, must match exactly.
  HELPER = <<~'RUBY'
    def check_export_compliance(ipa)
      overrides = ENV.keys.grep(/\A(PILOT|DELIVER)_/).sort
      unless overrides.empty?
        UI.user_error!("#{overrides.join(', ')} set: fastlane could answer export compliance or submit on its own")
      end
      if Actions.lane_context[SharedValues::FL_CHANGELOG]
        UI.user_error!("a changelog is set in the lane context: pilot would wait for processing and could answer export compliance")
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

  def digest(tree) = Digest::SHA256.hexdigest(shape(tree).inspect)

  # The shape of one option value, read where `ipa` is a local variable as it is in the lanes.
  def expression(source) = shape(Ripper.sexp("ipa = nil\n#{source}")[1].last)

  def each_node(node, &block)
    return unless node.is_a?(Array)

    yield node if node.first.is_a?(Symbol)
    node.each { |n| each_node(n, &block) }
  end

  def ident(node) = node.is_a?(Array) && %i[@ident @const].include?(node[0]) ? node[1] : nil

  # A method name as fastlane resolves actions: without ? and !, case ignored.
  def normal(name) = name&.delete("?!")&.downcase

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

  def local?(node, name) = node.is_a?(Array) && node[0] == :var_ref && ident(node[1]) == name && node[1][0] == :@ident

  # The name and statements of a lane's do-block, or nil.
  def lane(node)
    return nil unless node&.first == :method_add_block && node[2]&.first == :do_block

    name, args, recv = call(node[1])
    return nil if recv || !%w[lane private_lane].include?(name)

    sym = args_list(args)[0].first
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
      allowed = rule[:values][key]
      if allowed.nil?
        problems << "#{where}: #{name} must not pass #{key}"
      elsif allowed.none? { |source| shape(pair[2]) == expression(source) }
        problems << "#{where}: #{name} #{key} must be #{allowed.join(' or ')}"
      end
    end
    rule[:required].each do |key|
      problems << "#{where}: #{name} must pass #{key}: #{rule[:values][key].first}" unless seen.key?(key)
    end
    problems
  end

  def assigns_ipa?(stmt)
    each_node(stmt) { |n| return true if n[0] == :var_field && ident(n[1]) == "ipa" }
    false
  end

  # Problems inside a lane: early exits, rescue, and changes to `ipa` other than assignment.
  def lane_node_problems(lane_name, node)
    where = "Fastfile lane #{lane_name}"
    found = []
    found << "#{where}: #{FORBIDDEN_NODES[node.first]} is not allowed in a lane" if FORBIDDEN_NODES.key?(node.first)
    found << "#{where}: rescue is not allowed in a lane" if node.first == :bodystmt && node[2..4].any?
    if %i[call command_call method_add_arg].include?(node.first)
      name, _, recv = call(node)
      receiver = node.first == :method_add_arg ? node[1][1] : node[1]
      if recv && local?(receiver, "ipa") && name != "end_with?"
        found << "#{where}: ipa.#{name} is not allowed (the IPA must stay the one checked)"
      end
    end
    if node.first == :binary && local?(node[1], "ipa")
      found << "#{where}: ipa #{node[2]} is not allowed (the IPA must stay the one checked)"
    end
    found
  end

  # The joined text of every string in a call's arguments.
  def argument_text(args)
    parts = []
    each_node(args) { |n| parts << n[1] if n[0] == :@tstring_content }
    parts.join(" ")
  end

  # Problems with one node outside the reviewed helper.
  def node_problems(node, allowed)
    name, args, recv = call(node)
    found = []
    # An fcall is the name of a method_add_arg or method_add_block, judged there.
    if name && node.first != :fcall
      canonical = UPLOADS.keys.find { |u| normal(u) == normal(name) }
      if canonical && name != canonical
        found << "Fastfile: #{name} is not allowed (fastlane runs it as #{canonical}); spell it #{canonical}"
      elsif canonical && !recv && %i[method_add_arg command].include?(node.first)
        found << "Fastfile: #{name} must be a statement of a lane" unless allowed[node]
      elsif canonical || FORBIDDEN_CALLS.include?(normal(name)) || normal(name).include?("changelog")
        found << "Fastfile: #{name} is not allowed (store uploads go through the checked lanes only)"
      elsif name == "require" && !recv
        lib = args_list(args)[0].first&.dig(1, 1, 1)
        found << "Fastfile: require #{lib.inspect} is not allowed" unless ALLOWED_REQUIRES.include?(lib)
      end
      text = argument_text(args)
      found << "Fastfile: #{name} with #{text.strip.inspect} is not allowed" if text.match?(FORBIDDEN_TEXT)
    end
    case node.first
    when :@const, :@label
      label = node[1].delete_suffix(":")
      found << "Fastfile: #{label} is not allowed" if label.match?(FORBIDDEN_CONSTANTS) || label.match?(FORBIDDEN_TEXT)
    when :@tstring_content
      found << "Fastfile: the text #{node[1].strip.inspect} is not allowed" if node[1].match?(FORBIDDEN_TEXT)
    when :symbol
      sym = ident(node[1]).to_s
      if FORBIDDEN_CALLS.include?(normal(sym)) || UPLOADS.keys.include?(normal(sym)) || sym.match?(FORBIDDEN_CONSTANTS)
        found << "Fastfile: the symbol :#{sym} is not allowed"
      end
    end
    found
  end

  def rule_problems(tree)
    problems = []
    allowed = {}.compare_by_identity
    helpers = []
    build_checked = false

    each_node(tree) do |node|
      if node.first == :def && normal(ident(node[1])) == CHECK
        helpers << node
      elsif (name_body = lane(node))
        lane_name, body = name_body
        each_node(node[2]) { |n| problems.concat(lane_node_problems(lane_name, n)) }
        checked = false
        body.each do |stmt|
          name, args, recv = call(stmt)
          if !recv && name == CHECK && args_list(args)[0].size == 1 && local?(args_list(args)[0][0], "ipa")
            checked = true
          elsif stmt.first == :assign && ident(stmt[1][1]) == "ipa" && call(stmt[2])&.first == BUILD &&
                stmt[2].first == :vcall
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
        build_checked = checked && local?(body.last, "ipa") if lane_name == BUILD
      end
    end

    problems << "Fastfile: #{CHECK} must be defined once (found #{helpers.size})" unless helpers.size == 1
    if helpers.size == 1 && (ident(helpers[0][1]) != CHECK || shape(helpers[0]) != shape(Ripper.sexp(HELPER)[1][0]))
      problems << "Fastfile: #{CHECK} differs from the reviewed helper in scripts/release/check-fastlane-uploads.rb"
    end
    unless build_checked
      problems << "Fastfile lane #{BUILD}: must end with #{CHECK}(ipa) and then return ipa, with no new value for ipa"
    end

    helper_nodes = {}.compare_by_identity
    helpers.each { |h| each_node(h) { |n| helper_nodes[n] = true } }
    each_node(tree) { |node| problems.concat(node_problems(node, allowed)) unless helper_nodes[node] }
    problems
  end

  def problems(text, pinned: FASTFILE_SHAPE_SHA256)
    tree = Ripper.sexp(text)
    return ["Fastfile: Ruby can't parse it"] if tree.nil?

    problems = rule_problems(tree)
    if pinned && digest(tree) != pinned
      problems << "Fastfile: its code differs from the reviewed version (parse-tree SHA-256 #{digest(tree)}, reviewed " \
                  "#{pinned}). Re-review every upload path against these rules, then update FASTFILE_SHAPE_SHA256"
    end
    problems.uniq
  end
end

module FastlaneUploads
  module_function

  # The repository's files (tracked, or new and not ignored: a git-ignored local .env is the developer's
  # own environment, not the repository's), or every file when root is not a git checkout.
  def repository_files(root)
    begin
      listed = IO.popen(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                        err: File::NULL, &:read)
      return listed.split("\0") if $?.success?
    rescue SystemCallError
      nil # no git: read the folder
    end

    Dir.glob("**/*", File::FNM_DOTMATCH, base: root).select { |f| File.file?(File.join(root, f)) }
  end

  # Files fastlane loads without the Fastfile naming them.
  def repository_problems(root)
    problems = []
    files = repository_files(root)
    files.map { |f| f.split("/").first(2) }.select { |top, _| top.casecmp?("fastlane") }.uniq.sort.each do |top, name|
      next if top == "fastlane" && name && (FASTLANE_FILES + FASTLANE_OUTPUTS).include?(name)

      problems << "#{top}/#{name}: not a reviewed fastlane file (fastlane may load it on its own)"
    end
    files.map { |f| f.split("/").first }.uniq.sort.each do |name|
      next if name == "fastlane" || !name.match?(CONFIG_FILES)

      problems << "#{name}: fastlane may load it from the repository root on its own"
    end
    # Nor anywhere else: a fastlane folder or configuration file below the root would be read by a
    # fastlane run from that folder.
    files.each do |file|
      parts = file.split("/")
      next if parts.size < 2 || parts.first.casecmp?("fastlane") || parts.first.casecmp?(".fastlane")

      nested = parts[1..-2].find { |part| part.match?(/\A\.?fastlane\z/i) }
      config = parts.last.match?(CONFIG_FILES) && !parts.last.match?(/\A(fastlane|actions|\.env.*)\z/i)
      problems << "#{file}: fastlane configuration outside fastlane/ (a fastlane run from there would read it)" if nested || config
    end
    CONFIG_SHAPE_SHA256.each do |name, pinned|
      path = File.join(root, "fastlane", name)
      tree = File.file?(path) ? Ripper.sexp(File.read(path, encoding: "UTF-8")) : nil
      if tree.nil?
        problems << "fastlane/#{name}: missing or not Ruby"
      elsif digest(tree) != pinned
        problems << "fastlane/#{name}: its code differs from the reviewed version (parse-tree SHA-256 #{digest(tree)}, " \
                    "reviewed #{pinned}). Re-review it (it sets action options), then update CONFIG_SHAPE_SHA256"
      end
    end
    gems = File.read(File.join(root, "Gemfile"), encoding: "UTF-8").lines.map(&:strip).reject { |l| l.empty? || l.start_with?("#") }
    unless gems == ['source "https://rubygems.org"', 'gem "fastlane"']
      problems << "Gemfile: must load fastlane alone (no plugins or other code): #{gems.inspect}"
    end
    problems
  end

  def check(root)
    problems(File.read(File.join(root, "fastlane", "Fastfile"), encoding: "UTF-8")) + repository_problems(root)
  end
end

if $PROGRAM_NAME == __FILE__
  root = ARGV[0] || File.expand_path("../..", __dir__)
  found = FastlaneUploads.check(root)
  found.each { |p| warn "::error::#{p}" }
  abort("#{found.size} problem(s) in #{root}") unless found.empty?
  puts "fastlane uploads check the IPA's export compliance keys and never answer, wait, distribute or submit (#{root})"
end
