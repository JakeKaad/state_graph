#!/usr/bin/env ruby
# frozen_string_literal: true

require "date"
require "fileutils"
require "open3"
require "optparse"
require "rbconfig"

module StateGraphRelease
  class ReleaseError < StandardError; end

  CommandResult = Data.define(:stdout, :stderr, :success?)

  module Version
    SEMVER_PATTERN = /\A\d+\.\d+\.\d+(?:\.[a-zA-Z0-9]+)*\z/
    PLAIN_RELEASE_PATTERN = /\A(\d+)\.(\d+)\.(\d+)\z/
    HYPHEN_PRERELEASE_PATTERN = /\A\d+\.\d+\.\d+-/
    BUMP_KEYWORDS = %w[patch minor major].freeze
    VERSION_LINE_PATTERN = /(VERSION\s*=\s*")([^"]+)(")/

    module_function

    def extract(content)
      match = content.match(VERSION_LINE_PATTERN)
      raise ReleaseError, "Could not find VERSION constant in lib/state_graph/version.rb" unless match

      match[2]
    end

    def resolve(current:, requested:)
      raw = requested.to_s.strip
      raise ReleaseError, "Target version is required (patch, minor, major, or X.Y.Z)." if raw.empty?

      target = BUMP_KEYWORDS.include?(raw) ? bump_keyword(current, raw) : normalize_explicit(raw)
      ensure_greater!(current: current, target: target)
      target
    end

    def bump_file_content(content, target)
      raise ReleaseError, "Could not find VERSION constant in lib/state_graph/version.rb" unless content.match?(VERSION_LINE_PATTERN)

      content.sub(VERSION_LINE_PATTERN) { "#{Regexp.last_match(1)}#{target}#{Regexp.last_match(3)}" }
    end

    def bump_keyword(current, keyword)
      match = current.match(PLAIN_RELEASE_PATTERN)
      unless match
        raise ReleaseError, "Cannot use '#{keyword}' bump from prerelease version #{current}; pass an explicit version."
      end

      major, minor, patch = match.captures.map(&:to_i)
      case keyword
      when "patch" then "#{major}.#{minor}.#{patch + 1}"
      when "minor" then "#{major}.#{minor + 1}.0"
      when "major" then "#{major + 1}.0.0"
      end
    end

    def normalize_explicit(raw)
      cleaned = raw.delete_prefix("v")
      if cleaned.match?(HYPHEN_PRERELEASE_PATTERN)
        suggested = cleaned.tr("-", ".")
        raise ReleaseError, "Invalid RubyGems version '#{raw}': use dot notation for prereleases (e.g., #{suggested})."
      end

      unless cleaned.match?(SEMVER_PATTERN)
        raise ReleaseError, "Invalid version '#{raw}'. Expected patch, minor, major, or X.Y.Z[.pre]."
      end

      cleaned
    end

    def ensure_greater!(current:, target:)
      return if Gem::Version.new(target) > Gem::Version.new(current)

      raise ReleaseError, "Target version #{target} must be greater than current version #{current}."
    end
  end

  module Changelog
    UNRELEASED_PATTERN = /\A## \[Unreleased\]\s*\z/
    SECTION_HEADING_PATTERN = /\A## \[/
    REF_LINK_PATTERN = /\A\[[^\]]+\]:\s+https?:\/\//
    UNRELEASED_LINK_PREFIX = /\A\[Unreleased\]:/i
    UNRELEASED_LINK_PATTERN = /\A\[Unreleased\]:\s+(\S+)\/compare\/v(\S+?)\.\.\.HEAD\s*\z/

    module_function

    def promote(content, version:, date:)
      eol = content.include?("\r\n") ? "\r\n" : "\n"
      lines = content.gsub("\r\n", "\n").split("\n", -1)

      unreleased_idx = lines.index { |line| line.match?(UNRELEASED_PATTERN) }
      raise ReleaseError, "Could not find '## [Unreleased]' heading in CHANGELOG.md." unless unreleased_idx

      version_pattern = /\A## \[#{Regexp.escape(version)}\](?:\s|\z)/
      if lines.any? { |line| line.match?(version_pattern) }
        raise ReleaseError, "CHANGELOG.md already contains a section for version #{version}."
      end

      body_end = section_end_index(lines, unreleased_idx + 1)
      body = lines[(unreleased_idx + 1)...body_end]
      if body.none? { |line| !line.strip.empty? }
        raise ReleaseError, "CHANGELOG.md '## [Unreleased]' section is empty; add release notes before releasing."
      end

      updated = lines.dup
      updated.insert(unreleased_idx + 1, "", "## [#{version}] - #{date}")
      update_compare_links!(updated, version)
      updated.join(eol)
    end

    def extract_notes(content, version:)
      clean_version = version.to_s.strip.delete_prefix("v")
      lines = content.gsub("\r\n", "\n").split("\n", -1)
      heading_pattern = /\A## \[#{Regexp.escape(clean_version)}\](?:\s|\z)/

      heading_idx = lines.index { |line| line.match?(heading_pattern) }
      raise ReleaseError, "Could not find '## [#{clean_version}]' heading in CHANGELOG.md." unless heading_idx

      body_end = section_end_index(lines, heading_idx + 1)
      body = lines[(heading_idx + 1)...body_end]
      trim_blank_edges!(body)
      raise ReleaseError, "Release notes for version #{clean_version} are empty in CHANGELOG.md." if body.empty?

      body.join("\n")
    end

    def section_end_index(lines, start_idx)
      rel = lines[start_idx..].index do |line|
        line.match?(SECTION_HEADING_PATTERN) || line.match?(REF_LINK_PATTERN)
      end
      rel ? start_idx + rel : lines.length
    end

    def update_compare_links!(lines, version)
      link_idx = lines.index { |line| line.match?(UNRELEASED_LINK_PREFIX) }
      return unless link_idx

      match = lines[link_idx].match(UNRELEASED_LINK_PATTERN)
      unless match
        raise ReleaseError, "Unexpected '[Unreleased]:' compare link format in CHANGELOG.md: #{lines[link_idx]}"
      end

      base_url = match[1]
      previous_version = match[2]

      lines[link_idx] = "[Unreleased]: #{base_url}/compare/v#{version}...HEAD"
      lines.insert(link_idx + 1, "[#{version}]: #{base_url}/compare/v#{previous_version}...v#{version}")
    end

    def trim_blank_edges!(lines)
      lines.shift while !lines.empty? && lines.first.strip.empty?
      lines.pop while !lines.empty? && lines.last.strip.empty?
    end
  end

  class DefaultCommandRunner
    def self.env_with_gem_bins(current_path = ENV["PATH"].to_s, bin_dirs: default_gem_bin_dirs)
      existing = current_path.split(File::PATH_SEPARATOR).reject(&:empty?)
      normalized_existing = existing.map { |entry| normalize_path(entry) }
      missing = bin_dirs.reject { |dir| normalized_existing.include?(normalize_path(dir)) }
      { "PATH" => (missing + existing).join(File::PATH_SEPARATOR) }
    end

    def self.default_gem_bin_dirs
      dirs = Gem.path.map { |dir| File.join(dir, "bin") } + [ Gem.bindir ]
      dirs.uniq.select { |dir| Dir.exist?(dir) }
    end

    def self.normalize_path(path)
      cleaned = path.tr("\\", "/").chomp("/")
      Gem.win_platform? ? cleaned.downcase : cleaned
    end

    def run(cmd, chdir:)
      stdout, stderr, status = Open3.capture3(self.class.env_with_gem_bins, *cmd, chdir: chdir)
      CommandResult.new(stdout: stdout, stderr: stderr, success?: status.success?)
    end
  end

  class GitPreflight
    def initialize(command_runner:, root:)
      @command_runner = command_runner
      @root = root
    end

    def warnings(target:, allow_branch:, push:)
      list = []
      unless run_cmd([ "git", "rev-parse", "--is-inside-work-tree" ]).success?
        return [ "Not inside a git repository: #{root}" ]
      end

      branch = check_branch(list, allow_branch)
      check_clean_tree(list)
      check_local_tag(list, target)
      check_remote(list, target, branch) if push
      list
    end

    private

    attr_reader :command_runner, :root

    def check_branch(list, allow_branch)
      result = run_cmd([ "git", "rev-parse", "--abbrev-ref", "HEAD" ])
      branch = result.stdout.strip
      unless allow_branch || (result.success? && branch == "main")
        list << "Must release from 'main' branch (current: '#{branch}'). Pass --allow-branch to override."
      end
      branch
    end

    def check_clean_tree(list)
      result = run_cmd([ "git", "status", "--porcelain" ])
      return if result.success? && result.stdout.strip.empty?

      list << "Working tree is not clean. Commit or stash changes before releasing."
    end

    def check_local_tag(list, target)
      tag = "v#{target}"
      result = run_cmd([ "git", "rev-parse", "-q", "--verify", "refs/tags/#{tag}" ])
      list << "Git tag '#{tag}' already exists locally." if result.success?
    end

    def check_remote(list, target, branch)
      origin = run_cmd([ "git", "remote", "get-url", "origin" ])
      unless origin.success?
        list << "Git remote 'origin' is not configured. Pass --no-push to release locally."
        return
      end

      return unless check_remote_tag(list, target)

      check_remote_head(list, branch)
    end

    def check_remote_tag(list, target)
      tag = "v#{target}"
      remote_tag = run_cmd([ "git", "ls-remote", "--tags", "origin", "refs/tags/#{tag}" ])
      unless remote_tag.success?
        detail = remote_tag.stderr.strip
        list << "Could not query remote 'origin' (#{detail}). Pass --no-push to release locally."
        return false
      end

      list << "Git tag '#{tag}' already exists on origin." unless remote_tag.stdout.strip.empty?
      true
    end

    def check_remote_head(list, branch)
      return if branch.empty? || branch == "HEAD"

      remote_head = run_cmd([ "git", "ls-remote", "--heads", "origin", "refs/heads/#{branch}" ])
      unless remote_head.success?
        list << "Could not query remote branch 'origin/#{branch}' (#{remote_head.stderr.strip})."
        return
      end

      return if remote_head.stdout.strip.empty?

      remote_sha = remote_head.stdout.split.first
      return if run_cmd([ "git", "merge-base", "--is-ancestor", remote_sha, "HEAD" ]).success?

      list << "Local '#{branch}' is behind or diverged from 'origin/#{branch}'. Pull/rebase before releasing."
    end

    def run_cmd(cmd)
      command_runner.run(cmd, chdir: root)
    end
  end

  class CLI
    REPO_URL = "https://github.com/JakeKaad/state_graph"
    RUBYGEMS_URL = "https://rubygems.org/gems/state_graph/versions"
    VERSION_FILE = "lib/state_graph/version.rb"
    CHANGELOG_FILE = "CHANGELOG.md"
    LOCKFILE = "Gemfile.lock"
    GEMSPEC_FILE = "state_graph.gemspec"

    def self.run(argv)
      new.run(argv)
    end

    def initialize(
      root: File.expand_path("..", __dir__),
      stdout: $stdout,
      stderr: $stderr,
      command_runner: DefaultCommandRunner.new,
      today: -> { Time.now.utc.strftime("%Y-%m-%d") }
    )
      @root = root
      @stdout = stdout
      @stderr = stderr
      @command_runner = command_runner
      @today = today
      @preflight = GitPreflight.new(command_runner: command_runner, root: root)
    end

    def run(argv)
      options = default_options
      args = parse_options(argv.dup, options)
      return 0 if options[:help]
      return print_notes(options[:notes]) if options[:notes]

      execute_release(args, options)
    rescue ReleaseError, OptionParser::ParseError => e
      stderr.puts "Error: #{e.message}"
      1
    end

    private

    attr_reader :root, :stdout, :stderr, :command_runner, :today, :preflight

    def default_options
      {
        dry_run: false,
        push: true,
        allow_branch: false,
        skip_checks: false,
        date: nil,
        notes: nil,
        help: false
      }
    end

    def parse_options(argv, options)
      parser = build_parser(options)
      args = parser.parse(argv)
      stdout.puts parser if options[:help]
      args
    end

    def build_parser(options)
      OptionParser.new do |opts|
        opts.banner = "Usage: ruby script/release.rb <patch|minor|major|VERSION> [options]"
        opts.on("--dry-run", "Preview changes without modifying files or git state") { options[:dry_run] = true }
        opts.on("--no-push", "Commit and tag locally without pushing to origin") { options[:push] = false }
        opts.on("--allow-branch", "Allow releasing from a branch other than main") { options[:allow_branch] = true }
        opts.on("--skip-checks", "Skip rspec, steep, rubocop, and gem build checks") { options[:skip_checks] = true }
        opts.on("--date DATE", "Override release date (YYYY-MM-DD)") { |date| options[:date] = validate_date!(date) }
        opts.on("--notes VERSION", "Print CHANGELOG.md release notes for VERSION") { |ver| options[:notes] = ver }
        opts.on("-h", "--help", "Show this help message") { options[:help] = true }
      end
    end

    def validate_date!(raw)
      Date.iso8601(raw).strftime("%Y-%m-%d")
    rescue Date::Error
      raise ReleaseError, "Invalid --date '#{raw}'. Expected YYYY-MM-DD."
    end

    def print_notes(version)
      content = File.binread(path_for(CHANGELOG_FILE)).force_encoding("UTF-8")
      stdout.puts Changelog.extract_notes(content, version: version)
      0
    end

    def execute_release(args, options)
      raise ReleaseError, "Provide exactly one version argument (patch, minor, major, or X.Y.Z)." unless args.length == 1

      version_raw = File.binread(path_for(VERSION_FILE)).force_encoding("UTF-8")
      changelog_raw = File.binread(path_for(CHANGELOG_FILE)).force_encoding("UTF-8")

      current = Version.extract(version_raw)
      target = Version.resolve(current: current, requested: args.first)
      date = options[:date] || today.call

      new_version = Version.bump_file_content(version_raw, target)
      new_changelog = Changelog.promote(changelog_raw, version: target, date: date)
      notes = Changelog.extract_notes(new_changelog, version: target)

      warnings = preflight.warnings(target: target, allow_branch: options[:allow_branch], push: options[:push])
      return print_dry_run(current: current, target: target, date: date, notes: notes, warnings: warnings, options: options) if options[:dry_run]

      raise ReleaseError, warnings.first unless warnings.empty?

      apply_and_release(target: target, new_version: new_version, new_changelog: new_changelog, options: options)
    end

    def print_dry_run(current:, target:, date:, notes:, warnings:, options:)
      warnings.each { |warning| stdout.puts "[DRY-RUN WARN] #{warning}" }
      stdout.puts "[DRY-RUN] Release plan: #{current} -> #{target} (#{date})"
      stdout.puts "[DRY-RUN] Notes preview:\n#{notes}"
      stdout.puts "[DRY-RUN] Files to update: #{planned_files.join(', ')}"
      stdout.puts "[DRY-RUN] Commands:"
      planned_commands(target, options).each { |cmd| stdout.puts "  - #{cmd.join(' ')}" }
      0
    end

    def planned_files
      files = [ VERSION_FILE, CHANGELOG_FILE ]
      files << LOCKFILE if File.exist?(path_for(LOCKFILE))
      files
    end

    def planned_commands(target, options)
      commands = []
      commands << lockfile_cmd if File.exist?(path_for(LOCKFILE))
      commands.concat(verification_steps.map(&:last)) unless options[:skip_checks]
      commands << [ "git", "commit", "-m", "Release v#{target}" ]
      commands << [ "git", "tag", "-a", "v#{target}", "-m", "Release v#{target}" ]
      if options[:push]
        commands << [ "git", "push", "origin", "HEAD" ]
        commands << [ "git", "push", "origin", "v#{target}" ]
      end
      commands
    end

    def apply_and_release(target:, new_version:, new_changelog:, options:)
      snapshots = snapshot_files
      begin
        File.binwrite(path_for(VERSION_FILE), new_version)
        File.binwrite(path_for(CHANGELOG_FILE), new_changelog)
        run_step!(lockfile_cmd, "Failed to update Gemfile.lock", label: "bundle lock --local") if File.exist?(path_for(LOCKFILE))
        run_verification!(target) unless options[:skip_checks]
      rescue StandardError
        restore_files(snapshots)
        raise
      end

      commit_and_tag!(target)
      finish_push(target, options)
      0
    end

    def snapshot_files
      paths = [ VERSION_FILE, CHANGELOG_FILE ]
      paths << LOCKFILE if File.exist?(path_for(LOCKFILE))
      paths.to_h { |rel| [ rel, File.binread(path_for(rel)) ] }
    end

    def restore_files(snapshots)
      snapshots.each { |rel, bytes| File.binwrite(path_for(rel), bytes) }
    end

    def run_verification!(target)
      verification_steps.each do |label, cmd|
        run_step!(cmd, "#{label} failed", label: label)
      end
    ensure
      remove_built_gem(target)
    end

    def remove_built_gem(target)
      gem_path = path_for("state_graph-#{target}.gem")
      FileUtils.rm_f(gem_path) if File.exist?(gem_path)
    end

    def lockfile_cmd
      [ RbConfig.ruby, "-S", "bundle", "lock", "--local" ]
    end

    def verification_steps
      [
        [ "rspec", [ RbConfig.ruby, "-S", "bundle", "exec", "rspec" ] ],
        [ "steep check", [ RbConfig.ruby, "-S", "bundle", "exec", "steep", "check" ] ],
        [ "rubocop", [ RbConfig.ruby, "-S", "bundle", "exec", "rubocop" ] ],
        [ "gem build --strict", [ RbConfig.ruby, "-S", "gem", "build", GEMSPEC_FILE, "--strict" ] ]
      ]
    end

    def commit_and_tag!(target)
      files_to_stage = [ VERSION_FILE, CHANGELOG_FILE ]
      files_to_stage << LOCKFILE if run_cmd([ "git", "ls-files", "--error-unmatch", LOCKFILE ]).success?

      run_step!([ "git", "add", *files_to_stage ], "git add failed")
      run_step!([ "git", "commit", "-m", "Release v#{target}" ], "git commit failed")
      run_step!([ "git", "tag", "-a", "v#{target}", "-m", "Release v#{target}" ], "git tag failed")
    end

    def finish_push(target, options)
      if options[:push]
        run_step!([ "git", "push", "origin", "HEAD" ], "git push origin HEAD failed")
        run_step!([ "git", "push", "origin", "v#{target}" ], "git push origin v#{target} failed")
        stdout.puts "Released v#{target} tag to origin."
        stdout.puts "Workflow: #{REPO_URL}/actions/workflows/release.yml"
        stdout.puts "RubyGems: #{RUBYGEMS_URL}/#{target}"
      else
        stdout.puts "Prepared release v#{target} locally (--no-push)."
        stdout.puts "To publish, run:"
        stdout.puts "  git push origin HEAD"
        stdout.puts "  git push origin v#{target}"
      end
    end

    def run_step!(cmd, message, label: nil)
      display = label || cmd.join(" ")
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = run_cmd(cmd)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      if result.success?
        stdout.puts format("[PASS] %s (%.1fs)", display, elapsed)
        return result
      end

      stdout.puts format("[FAIL] %s (%.1fs)", display, elapsed)
      stderr.write(result.stdout) unless result.stdout.empty?
      stderr.write(result.stderr) unless result.stderr.empty?
      raise ReleaseError, message
    end

    def run_cmd(cmd)
      command_runner.run(cmd, chdir: root)
    end

    def path_for(relative_path)
      File.join(root, relative_path)
    end
  end
end

exit StateGraphRelease::CLI.run(ARGV) if __FILE__ == $PROGRAM_NAME
