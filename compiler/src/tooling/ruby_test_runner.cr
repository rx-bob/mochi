require "file_utils"
require "json"
require "path"
require "random"
require "./coverage_paths"
require "./installation_paths"

class RubyTestRunner
  RECORDER_SOURCE = {{ read_file("#{__DIR__}/../../../runtime/test/mochi_test_recorder.rb") }}
  BROWSER_RUNNER  = {{ read_file("#{__DIR__}/../../../e2e/mochi_test_runner.cjs") }}
  COVERAGE_HELPER = {{ read_file("#{__DIR__}/../../../e2e/mochi_coverage.cjs") }}

  def run(project_path : String, browsers = "chromium,firefox,webkit", test_file : String? = nil, coverage : Bool = true) : Int32
    project_root = File.expand_path(project_path)
    artifact_path = File.join(project_root, CoveragePaths::ARTIFACT_RELATIVE_PATH)
    begin
      # A failed run must not leave an earlier report looking current. Delete
      # only a regular file: a directory is a real write error the runner must
      # still report, not disposable output.
      File.delete(artifact_path) if File.file?(artifact_path)
    rescue ex
      STDERR.puts "mochi test: cannot remove stale coverage artifact #{artifact_path}: #{ex.message}"
      return 2
    end

    selected = browsers == "all" ? %w[chromium firefox webkit] : browsers.split(",").map(&.strip)
    unless !selected.empty? && selected.uniq == selected && (selected - %w[chromium firefox webkit]).empty?
      STDERR.puts "mochi test: unsupported browser selection '#{browsers}'; choose chromium, firefox, webkit, or all"
      return 2
    end
    test_dir = File.join(project_root, "test")
    unless File.directory?(File.join(project_root, "lib"))
      STDERR.puts "mochi test: #{project_root} has no lib/ directory"
      return 2
    end
    unless File.directory?(test_dir)
      STDERR.puts "mochi test: no test/ directory in #{project_root}"
      return 2
    end

    node_modules = begin
      InstallationPaths.new.required_test_dependencies!
    rescue ex
      STDERR.puts "mochi test: #{ex.message}"
      return 2
    end
    begin
      InstallationPaths.new.validate_test_dependencies!(node_modules)
    rescue ex
      STDERR.puts "mochi test: #{ex.message}"
      return 2
    end

    workspace = File.join(Dir.tempdir, "mochi-test-#{Random.new.hex(8)}")
    stage_dir = File.join(workspace, "project")
    bundle_dir = File.join(workspace, "bundle")
    plan_path = File.join(workspace, "test-plan.json")
    runner_path = File.join(workspace, "mochi_test_runner.cjs")
    coverage_path = File.join(workspace, "mochi_coverage.cjs")
    FileUtils.mkdir_p(stage_dir)

    begin
      stage_project(project_root, stage_dir)
      File.write(runner_path, BROWSER_RUNNER)
      File.write(coverage_path, COVERAGE_HELPER)

      recorder_args = ["-e", RECORDER_SOURCE, test_dir, plan_path]
      recorder_args << test_file if test_file
      status = Process.run(
        command: "ruby",
        args: recorder_args,
        chdir: project_root,
        output: STDOUT,
        error: STDERR
      )
      return status.exit_code unless status.success?

      Dir.cd(workspace) do
        # Test bundles carry the component coverage inventory. Ordinary
        # `mochi -i` builds leave their descriptors unchanged.
        BuildMain.new.build(stage_dir, bundle_dir, false, false, coverage: coverage)
      end

      File.write(File.join(bundle_dir, "index.html"), <<-HTML)
        <!doctype html>
        <html><head><meta charset="utf-8"><script src="mochi-loader.js"></script></head>
        <body></body></html>
        HTML

      env = {"NODE_PATH" => node_modules}
      browser_status = Process.run(
        command: "node",
        args: [runner_path, bundle_dir, plan_path, selected.join(","),
               coverage ? "coverage" : "no-coverage", test_file ? "partial" : "full", project_root,
               CoveragePaths::ARTIFACT_RELATIVE_PATH],
        chdir: workspace,
        env: env,
        output: STDOUT,
        error: STDERR
      )
      browser_status.exit_code
    rescue ex
      STDERR.puts "mochi test: #{ex.message}"
      1
    ensure
      FileUtils.rm_rf(workspace) if Dir.exists?(workspace)
    end
  end

  private def stage_project(project_root : String, stage_dir : String) : Nil
    %w[lib icons public].each do |name|
      source = File.join(project_root, name)
      next unless Dir.exists?(source)
      FileUtils.cp_r(source, stage_dir)
    end
    Dir.children(project_root).each do |name|
      source = File.join(project_root, name)
      next unless File.file?(source)
      next unless {".css", ".svg", ".png", ".jpg", ".jpeg", ".gif", ".ico", ".woff", ".woff2"}.includes?(File.extname(name).downcase)
      FileUtils.cp(source, stage_dir)
    end
  end
end
