# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"
require_relative "../../script/release"

RSpec.describe "state_graph release script" do # rubocop:disable RSpec/DescribeClass
  let(:sample_version_rb) do
    <<~RUBY
      module StateGraph
        VERSION = "0.2.0".freeze
      end
    RUBY
  end

  let(:sample_changelog) do
    <<~MARKDOWN
      # Changelog

      ## [Unreleased]

      ### Added
      - Added streaming support.

      ## [0.2.0] - 2026-12-24

      ### Added
      - Added checkpointing.

      [Unreleased]: https://github.com/JakeKaad/state_graph/compare/v0.2.0...HEAD
      [0.2.0]: https://github.com/JakeKaad/state_graph/compare/v0.1.0...v0.2.0
    MARKDOWN
  end

  def build_workspace(dir, version_content: sample_version_rb, changelog_content: sample_changelog, lockfile: true)
    FileUtils.mkdir_p(File.join(dir, "lib", "state_graph"))
    File.binwrite(File.join(dir, "lib", "state_graph", "version.rb"), version_content)
    File.binwrite(File.join(dir, "CHANGELOG.md"), changelog_content)
    File.binwrite(File.join(dir, "Gemfile.lock"), "state_graph (0.2.0)\n") if lockfile
  end

  def fake_runner(overrides = {})
    calls = []
    runner = Object.new
    runner.define_singleton_method(:run) do |cmd, chdir:|
      calls << cmd
      key = cmd.join(" ")
      handler = overrides.find { |pattern, _| pattern.is_a?(Regexp) ? key.match?(pattern) : key == pattern }
      handler ? handler[1].call(cmd, chdir) : StateGraphRelease::CommandResult.new(stdout: "", stderr: "", success?: true)
    end
    [ runner, calls ]
  end

  def ok(stdout = "")
    ->(_cmd, _chdir) { StateGraphRelease::CommandResult.new(stdout: stdout, stderr: "", success?: true) }
  end

  def fail_cmd(stderr = "boom")
    ->(_cmd, _chdir) { StateGraphRelease::CommandResult.new(stdout: "", stderr: stderr, success?: false) }
  end

  def base_git_handlers(branch: "main", status: "", remote_tags: "", remote_heads: "")
    {
      "git rev-parse --is-inside-work-tree" => ok("true\n"),
      "git rev-parse --abbrev-ref HEAD" => ok("#{branch}\n"),
      "git status --porcelain" => ok(status),
      /\Agit rev-parse -q --verify refs\/tags\// => fail_cmd(""),
      "git remote get-url origin" => ok("https://github.com/JakeKaad/state_graph.git\n"),
      /\Agit ls-remote --tags origin/ => ok(remote_tags),
      /\Agit ls-remote --heads origin/ => ok(remote_heads),
      /\Agit merge-base --is-ancestor/ => ok(""),
      "git ls-files --error-unmatch Gemfile.lock" => fail_cmd("")
    }
  end

  describe StateGraphRelease::Version do
    it "extracts and bumps patch, minor, and major keywords" do
      expect(described_class.extract(sample_version_rb)).to eq("0.2.0")
      expect(described_class.resolve(current: "0.2.0", requested: "patch")).to eq("0.2.1")
      expect(described_class.resolve(current: "0.2.0", requested: "minor")).to eq("0.3.0")
      expect(described_class.resolve(current: "0.2.0", requested: "major")).to eq("1.0.0")
    end

    it "accepts explicit versions including leading v and dot prereleases" do
      expect(described_class.resolve(current: "0.2.0", requested: "v0.3.0")).to eq("0.3.0")
      expect(described_class.resolve(current: "0.2.0", requested: "0.3.0.rc1")).to eq("0.3.0.rc1")
    end

    it "rejects hyphenated prereleases, downgrades, and keyword bumps from prereleases" do
      expect { described_class.resolve(current: "0.2.0", requested: "0.3.0-rc1") }
        .to raise_error(StateGraphRelease::ReleaseError, /dot notation/)
      expect { described_class.resolve(current: "0.2.0", requested: "0.2.0") }
        .to raise_error(StateGraphRelease::ReleaseError, /greater than/)
      expect { described_class.resolve(current: "0.3.0.rc1", requested: "patch") }
        .to raise_error(StateGraphRelease::ReleaseError, /prerelease/)
    end

    it "preserves CRLF line endings when bumping version.rb" do
      crlf = sample_version_rb.gsub("\n", "\r\n")
      updated = described_class.bump_file_content(crlf, "0.3.0")

      expect(updated).to include('VERSION = "0.3.0".freeze')
      expect(updated).to include("\r\n")
    end
  end

  describe StateGraphRelease::Changelog do
    it "promotes Unreleased notes and updates compare links" do
      promoted = described_class.promote(sample_changelog, version: "0.3.0", date: "2026-12-25")

      expect(promoted).to include("## [Unreleased]\n\n## [0.3.0] - 2026-12-25\n\n### Added\n- Added streaming support.")
      expect(promoted).to include("[Unreleased]: https://github.com/JakeKaad/state_graph/compare/v0.3.0...HEAD")
      expect(promoted).to include("[0.3.0]: https://github.com/JakeKaad/state_graph/compare/v0.2.0...v0.3.0")
    end

    it "preserves CRLF line endings and tolerates trailing spaces on Unreleased" do
      crlf = sample_changelog.sub("## [Unreleased]", "## [Unreleased]  ").gsub("\n", "\r\n")
      promoted = described_class.promote(crlf, version: "0.3.0", date: "2026-12-25")

      expect(promoted).to include("## [Unreleased]  \r\n\r\n## [0.3.0] - 2026-12-25\r\n")
    end

    it "rejects an empty Unreleased section, duplicate version, or malformed compare link" do
      empty_changelog = "## [Unreleased]\n\n## [0.2.0] - 2026-12-24\n\n- Notes\n"
      malformed = sample_changelog.sub("...HEAD", "..HEAD")

      expect { described_class.promote(empty_changelog, version: "0.3.0", date: "2026-12-25") }
        .to raise_error(StateGraphRelease::ReleaseError, /empty/)
      expect { described_class.promote(sample_changelog, version: "0.2.0", date: "2026-12-25") }
        .to raise_error(StateGraphRelease::ReleaseError, /already contains/)
      expect { described_class.promote(malformed, version: "0.3.0", date: "2026-12-25") }
        .to raise_error(StateGraphRelease::ReleaseError, /compare link/)
    end

    it "extracts release notes without headings or compare links" do
      expect(described_class.extract_notes(sample_changelog, version: "v0.2.0"))
        .to eq("### Added\n- Added checkpointing.")
    end

    it "raises when requested version notes are missing or empty" do
      expect { described_class.extract_notes(sample_changelog, version: "0.9.0") }
        .to raise_error(StateGraphRelease::ReleaseError, /Could not find/)
      expect { described_class.extract_notes("## [0.2.0] - 2026-12-24\n\n", version: "0.2.0") }
        .to raise_error(StateGraphRelease::ReleaseError, /empty/)
    end
  end

  describe StateGraphRelease::DefaultCommandRunner do
    it "prepends missing gem bin dirs without duplicating existing entries" do
      sep = File::PATH_SEPARATOR
      env = described_class.env_with_gem_bins("/existing/bin#{sep}/gem/a/bin", bin_dirs: [ "/gem/a/bin", "/gem/b/bin" ])

      expect(env["PATH"]).to eq([ "/gem/b/bin", "/existing/bin", "/gem/a/bin" ].join(sep))
    end
  end

  describe StateGraphRelease::CLI do
    def make_cli(dir, runner:, out: StringIO.new, err: StringIO.new)
      described_class.new(root: dir, stdout: out, stderr: err, command_runner: runner, today: -> { "2026-12-25" })
    end

    it "prints release notes with --notes and exits 0" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        out = StringIO.new
        runner, = fake_runner
        code = make_cli(dir, runner: runner, out: out).run([ "--notes", "0.2.0" ])

        expect(code).to eq(0)
        expect(out.string).to eq("### Added\n- Added checkpointing.\n")
      end
    end

    it "previews --dry-run without modifying files even on a dirty tree" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        out = StringIO.new
        runner, = fake_runner(base_git_handlers(status: " M README.md\n"))
        code = make_cli(dir, runner: runner, out: out).run([ "minor", "--dry-run" ])

        expect(code).to eq(0)
        expect(out.string).to include("[DRY-RUN WARN]", "0.2.0 -> 0.3.0", "Added streaming support.")
        expect(File.binread(File.join(dir, "lib", "state_graph", "version.rb"))).to eq(sample_version_rb)
      end
    end

    it "bumps files, verifies, commits, tags, and pushes by default" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        runner, calls = fake_runner(base_git_handlers)
        code = make_cli(dir, runner: runner).run([ "minor" ])

        expect(code).to eq(0)
        expect(calls).to include([ "git", "tag", "-a", "v0.3.0", "-m", "Release v0.3.0" ])
        expect(calls).to include([ "git", "push", "origin", "HEAD" ])
        expect(calls).to include([ "git", "push", "origin", "v0.3.0" ])
      end
    end

    it "stages Gemfile.lock only when it is tracked by git" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        tracked = base_git_handlers.merge("git ls-files --error-unmatch Gemfile.lock" => ok("Gemfile.lock\n"))
        runner, calls = fake_runner(tracked)
        code = make_cli(dir, runner: runner).run([ "minor", "--no-push", "--skip-checks" ])

        expect(code).to eq(0)
        expect(calls).to include([ "git", "add", "lib/state_graph/version.rb", "CHANGELOG.md", "Gemfile.lock" ])
      end
    end

    it "rolls back version, changelog, and Gemfile.lock when verification fails" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        overrides = base_git_handlers.merge(
          /bundle lock --local/ => ->(_c, d) { File.binwrite(File.join(d, "Gemfile.lock"), "state_graph (0.3.0)\n"); ok("").call(nil, nil) },
          /bundle exec rspec/ => fail_cmd("spec failed")
        )
        runner, calls = fake_runner(overrides)
        code = make_cli(dir, runner: runner).run([ "minor", "--no-push" ])

        expect(code).to eq(1)
        expect(File.binread(File.join(dir, "lib", "state_graph", "version.rb"))).to eq(sample_version_rb)
        expect(File.binread(File.join(dir, "Gemfile.lock"))).to eq("state_graph (0.2.0)\n")
        expect(calls.map { |c| c.first(2) }).not_to include([ "git", "commit" ])
      end
    end

    it "removes any built .gem artifact even when gem build fails" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        gem_step = ->(_c, d) { File.binwrite(File.join(d, "state_graph-0.3.0.gem"), "x"); fail_cmd("bad").call(nil, nil) }
        runner, = fake_runner(base_git_handlers.merge(/gem build/ => gem_step))
        code = make_cli(dir, runner: runner).run([ "minor", "--no-push" ])

        expect(code).to eq(1)
        expect(File.exist?(File.join(dir, "state_graph-0.3.0.gem"))).to be(false)
      end
    end

    it "aborts on remote ls-remote failure, existing remote tag, or diverged branch" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        offline, = fake_runner(base_git_handlers.merge(/\Agit ls-remote --tags origin/ => fail_cmd("offline")))
        tagged, = fake_runner(base_git_handlers(remote_tags: "abc\trefs/tags/v0.3.0\n"))
        behind, = fake_runner(base_git_handlers(remote_heads: "abc\trefs/heads/main\n").merge(/\Agit merge-base --is-ancestor/ => fail_cmd("")))

        expect(make_cli(dir, runner: offline).run([ "minor" ])).to eq(1)
        expect(make_cli(dir, runner: tagged).run([ "minor" ])).to eq(1)
        expect(make_cli(dir, runner: behind).run([ "minor" ])).to eq(1)
      end
    end

    it "aborts on dirty tree, non-main branch, or existing local tag" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        dirty, = fake_runner(base_git_handlers(status: " M README.md\n"))
        branch, = fake_runner(base_git_handlers(branch: "feat/test"))
        tagged, = fake_runner(base_git_handlers.merge(/\Agit rev-parse -q --verify refs\/tags\// => ok("abc\n")))

        expect(make_cli(dir, runner: dirty).run([ "minor" ])).to eq(1)
        expect(make_cli(dir, runner: branch).run([ "minor" ])).to eq(1)
        expect(make_cli(dir, runner: tagged).run([ "minor" ])).to eq(1)
      end
    end

    it "validates --date format and positional argument count" do
      Dir.mktmpdir do |dir|
        build_workspace(dir)
        runner, = fake_runner(base_git_handlers)
        err = StringIO.new

        expect(make_cli(dir, runner: runner, err: err).run([ "minor", "--date", "bad-date" ])).to eq(1)
        expect(make_cli(dir, runner: runner, err: err).run([])).to eq(1)
        expect(make_cli(dir, runner: runner, err: err).run([ "minor", "patch" ])).to eq(1)
      end
    end

    it "commits and creates an annotated tag against a real git repository" do
      Dir.mktmpdir do |dir|
        build_workspace(dir, lockfile: false)
        system("git", "init", "-b", "main", chdir: dir, out: File::NULL, err: File::NULL)
        system("git", "config", "user.email", "test@example.com", chdir: dir, out: File::NULL, err: File::NULL)
        system("git", "config", "user.name", "Test User", chdir: dir, out: File::NULL, err: File::NULL)
        system("git", "add", ".", chdir: dir, out: File::NULL, err: File::NULL)
        system("git", "commit", "-m", "initial", chdir: dir, out: File::NULL, err: File::NULL)

        code = described_class.new(root: dir, stdout: StringIO.new, stderr: StringIO.new, today: -> { "2026-12-25" })
          .run([ "minor", "--no-push", "--skip-checks" ])

        expect(code).to eq(0)
        expect(`git -C "#{dir}" tag -l v0.3.0`.strip).to eq("v0.3.0")
        expect(`git -C "#{dir}" log -1 --pretty=%s`.strip).to eq("Release v0.3.0")
      end
    end
  end
end
