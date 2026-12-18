# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

require_relative "../scripts/build_spinel"

# Verifies that the Sorbet-stripped Spinel staging tree loads and runs on CRuby 4
# without Bundler, RubyGems, sorbet-runtime, or banned native/stdlib dependencies.
class SpinelGemFreeTest < Minitest::Test
  FORBIDDEN_FEATURE_PATTERN = /sorbet-runtime|nokolexbor|\bffi\b|psych|rbconfig|rubygems|bundler/i

  @shared_stage_root = nil

  def self.shared_stage_dir
    return @shared_stage_root if @shared_stage_root

    dir = Dir.mktmpdir("mochi-spinel-gemfree-")
    stage_dir = File.join(dir, "stage")
    MochiSpinelBuild.stage!(stage_dir: stage_dir, root: File.expand_path("..", __dir__))
    @shared_stage_root = stage_dir
    Minitest.after_run { FileUtils.rm_rf(dir) }
    @shared_stage_root
  end

  def ruby_bin
    RbConfig.ruby
  end

  def repo_root
    File.expand_path("../..", __dir__)
  end

  def gem_free_env
    { "BUNDLE_GEMFILE" => "/nonexistent" }
  end

  def test_staged_tree_runs_version_and_lint_gem_free
    stage_dir = self.class.shared_stage_dir
    entry = File.join(stage_dir, "spinel_main.rb")

    stdout, stderr, status = Open3.capture3(gem_free_env, ruby_bin, "--disable-gems", entry, "--version")
    assert status.success?, "expected --version to succeed, got #{status.exitstatus}: #{stderr}"
    assert_equal "Mochi v0.3\n", stdout

    fixture_dir = File.join(repo_root, "e2e", "fixtures", "ui_contracts")
    stdout, stderr, status = Open3.capture3(gem_free_env, ruby_bin, "--disable-gems", entry, "lint", "-i", fixture_dir)
    assert status.success?, "expected lint to succeed, got #{status.exitstatus}: #{stdout}\n#{stderr}"
  end

  def test_every_staged_file_loads_without_gems_or_sorbet_leaks
    stage_dir = self.class.shared_stage_dir
    compat_dir = File.join(stage_dir, "src", "compat")
    src_dir = File.join(stage_dir, "src")

    script = <<~RUBY
      Dir.glob(#{File.join(src_dir, "**", "*.rb").inspect}).sort.each do |file|
        next if file.include?("/src/compat/")
        require file
      end
      puts "VERSION=" + Mochi::VERSION
      leaks = $LOADED_FEATURES.grep(#{FORBIDDEN_FEATURE_PATTERN.inspect})
      abort("LEAKS=" + leaks.inspect) unless leaks.empty?
    RUBY

    stdout, stderr, status = Open3.capture3(
      gem_free_env,
      ruby_bin,
      "--disable-gems",
      "-I#{compat_dir}",
      "-I#{src_dir}",
      "-rmochi",
      "-e",
      script
    )
    assert status.success?, "expected all staged files to load gem-free, got #{status.exitstatus}: #{stderr}"
    assert_includes stdout, "VERSION=0.3"
  end
end
