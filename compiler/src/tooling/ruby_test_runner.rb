# typed: strict

require "fileutils"
require "json"
require "securerandom"
require "tmpdir"
require "sorbet-runtime"
require_relative "coverage_paths"
require_relative "installation_paths"
require_relative "../entrypoints/building/build_main"

module Mochi
  class RubyTestRunner
    extend T::Sig
    STATIC_ASSET_EXTS = T.let(%w[.css .svg .png .jpg .jpeg .gif .ico .woff .woff2].freeze, T::Array[String])
    HOMEBREW_RUBY = T.let("/opt/homebrew/opt/ruby/bin/ruby", String)

    sig { params(environment: T::Hash[String, String], homebrew_ruby: String).void }
    def initialize(environment: ENV.to_h, homebrew_ruby: HOMEBREW_RUBY)
      @environment = T.let(environment, T::Hash[String, String])
      @homebrew_ruby = T.let(homebrew_ruby, String)
    end

    sig { params(project_path: String, browsers: String, test_file: T.nilable(String), coverage: T::Boolean, output: IO, error: IO).returns(Integer) }
    def run(project_path, browsers: "chromium,firefox,webkit", test_file: nil, coverage: true, output: $stdout, error: $stderr)
      project_root = File.expand_path(project_path)
      artifact_path = File.join(project_root, CoveragePaths::ARTIFACT_RELATIVE_PATH)
      begin
        File.delete(artifact_path) if File.file?(artifact_path)
      rescue SystemCallError => exception
        error.puts("mochi test: cannot remove stale coverage artifact #{artifact_path}: #{exception.message}")
        return 2
      end

      selected = browsers == "all" ? %w[chromium firefox webkit] : browsers.split(",").map(&:strip)
      unless !selected.empty? && selected.uniq == selected && (selected - %w[chromium firefox webkit]).empty?
        error.puts("mochi test: unsupported browser selection '#{browsers}'; choose chromium, firefox, webkit, or all")
        return 2
      end
      unless File.directory?(File.join(project_root, "lib"))
        error.puts("mochi test: #{project_root} has no lib/ directory")
        return 2
      end
      test_dir = File.join(project_root, "test")
      unless File.directory?(test_dir)
        error.puts("mochi test: no test/ directory in #{project_root}")
        return 2
      end
      ruby_executable = begin
        resolve_ruby_executable
      rescue StandardError => exception
        error.puts("mochi test: #{exception.message}")
        return 2
      end
      paths = InstallationPaths.new(environment: @environment)
      node_modules = begin
        dependencies = paths.required_test_dependencies!
        paths.validate_test_dependencies!(dependencies)
        dependencies
      rescue StandardError => exception
        error.puts("mochi test: #{exception.message}")
        return 2
      end

      workspace = Dir.mktmpdir("mochi-test-")
      stage_dir = File.join(workspace, "project")
      bundle_dir = File.join(workspace, "bundle")
      plan_path = File.join(workspace, "test-plan.json")
      runner_path = File.join(workspace, "mochi_test_runner.cjs")
      coverage_path = File.join(workspace, "mochi_coverage.cjs")
      FileUtils.mkdir_p(stage_dir)
      begin
        stage_project(project_root, stage_dir)
        File.write(runner_path, File.read(File.join(paths.development_root, "e2e/mochi_test_runner.cjs")))
        File.write(coverage_path, File.read(File.join(paths.development_root, "e2e/mochi_coverage.cjs")))
        recorder = File.read(File.join(paths.development_root, "runtime/test/mochi_test_recorder.rb"))
        recorder_args = [ruby_executable, "-e", recorder, test_dir, plan_path]
        recorder_args << test_file if test_file
        status = run_process(recorder_args, project_root, output, error, recorder_environment)
        return status unless status.zero?

        Dir.chdir(workspace) do
          BuildMain.new.build(stage_dir, bundle_dir, false, false, coverage: coverage)
        end
        File.write(File.join(bundle_dir, "index.html"), <<~HTML)
          <!doctype html>
          <html><head><meta charset="utf-8"><script src="mochi-loader.js"></script></head>
          <body></body></html>
        HTML
        runner_args = ["node", runner_path, bundle_dir, plan_path, selected.join(","),
          coverage ? "coverage" : "no-coverage", test_file ? "partial" : "full", project_root,
          CoveragePaths::ARTIFACT_RELATIVE_PATH]
        run_process(runner_args, workspace, output, error, "NODE_PATH" => node_modules)
      rescue StandardError => exception
        error.puts("mochi test: #{exception.message}")
        1
      ensure
        FileUtils.rm_rf(workspace)
      end
    end

    private

    sig { returns(String) }
    def resolve_ruby_executable
      if @environment.key?("MOCHI_RUBY")
        override = @environment.fetch("MOCHI_RUBY")
        if override.strip.empty?
          raise "MOCHI_RUBY is empty; set MOCHI_RUBY to an executable Ruby interpreter"
        end
        expanded = File.expand_path(override)
        return expanded if executable_file?(expanded)

        raise "MOCHI_RUBY points to invalid Ruby executable #{expanded}; set MOCHI_RUBY to an executable Ruby interpreter or unset it"
      end

      @environment.fetch("PATH", "").split(File::PATH_SEPARATOR).each do |directory|
        next if directory.empty?

        candidate = File.expand_path(File.join(directory, "ruby"))
        return candidate if executable_file?(candidate)
      end

      return @homebrew_ruby if executable_file?(@homebrew_ruby)

      raise "Ruby interpreter not found on PATH or at #{@homebrew_ruby}; install Ruby or set MOCHI_RUBY before running `mochi test`"
    end

    sig { params(path: String).returns(T::Boolean) }
    def executable_file?(path)
      File.file?(path) && File.executable?(path)
    end

    sig { returns(T::Hash[String, T.nilable(String)]) }
    def recorder_environment
      return {} unless @environment.key?("BUNDLER_SETUP") || @environment.key?("BUNDLE_BIN_PATH")

      env = T.let({}, T::Hash[String, T.nilable(String)])
      %w[BUNDLE_BIN_PATH BUNDLE_GEMFILE BUNDLE_LOCKFILE BUNDLER_SETUP BUNDLER_VERSION RUBYLIB RUBYOPT].each do |key|
        orig_key = "BUNDLER_ORIG_#{key}"
        if key.start_with?("BUNDLE")
          env[key] = nil
        elsif @environment.key?(orig_key)
          orig_value = @environment.fetch(orig_key)
          env[key] = orig_value == "BUNDLER_ENVIRONMENT_PRESERVER_INTENTIONALLY_NIL" ? nil : orig_value
        else
          env[key] = nil
        end
      end
      env
    end

    sig { params(project_root: String, stage_dir: String).void }
    def stage_project(project_root, stage_dir)
      %w[lib icons public].each do |name|
        source = File.join(project_root, name)
        FileUtils.cp_r(source, stage_dir) if File.directory?(source)
      end
      Dir.children(project_root).each do |name|
        source = File.join(project_root, name)
        next unless File.file?(source) && STATIC_ASSET_EXTS.include?(File.extname(name).downcase)
        FileUtils.cp(source, File.join(stage_dir, name))
      end
    end

    sig { params(arguments: T::Array[String], directory: String, output: IO, error: IO, environment: T::Hash[String, T.nilable(String)]).returns(Integer) }
    def run_process(arguments, directory, output, error, environment = {})
      pid = T.unsafe(Process).spawn(environment, *arguments, chdir: directory, out: output, err: error)
      _child, status = Process.wait2(pid)
      T.must(status).exitstatus || 1
    end
  end
end
