# typed: false
# frozen_string_literal: true

# Stages a Sorbet-stripped copy of compiler-rb/src/ (plus spinel/ C bridges and
# spinel_main.rb) and optionally invokes `spin build`.
#
# Gem-free CRuby 4 dry-run gate (no bundler, no sorbet-runtime):
#   /opt/homebrew/opt/ruby/bin/ruby compiler-rb/scripts/build_spinel.rb \
#     --stage-only --stage-dir /tmp/mochi-e1s3-stage
#
#   BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
#     /tmp/mochi-e1s3-stage/spinel_main.rb --version
#
#   BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
#     /tmp/mochi-e1s3-stage/spinel_main.rb lint -i compiler/motestproj
#
#   BUNDLE_GEMFILE=/nonexistent \
#     MRBC=/path/to/mrbc \
#     MOCHI_GVM_DIR=/path/to/mochi-gvm \
#     MOCHI_COMPILER=/path/to/compiler/mochi \
#     /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
#     /tmp/mochi-e1s3-stage/spinel_main.rb -i compiler/motestproj -o /tmp/mochi-stripped-out
#
#   BUNDLE_GEMFILE=/nonexistent /opt/homebrew/opt/ruby/bin/ruby --disable-gems \
#     -I/tmp/mochi-e1s3-stage/src/compat -I/tmp/mochi-e1s3-stage/src \
#     -rmochi -e 'puts Mochi::VERSION'

require "fileutils"
require "optparse"
require "tmpdir"

module MochiSpinelBuild
  module_function

  def compiler_rb_root
    File.expand_path("..", __dir__)
  end

  def load_type_stripper!(root)
    stripper_path = File.join(root, "src", "sorbet", "type_stripper.rb")
    require stripper_path
  rescue LoadError => error
    raise unless error.path == "sorbet-runtime"

    gemfile = File.join(root, "Gemfile")
    raise unless File.file?(gemfile)

    ENV["BUNDLE_GEMFILE"] ||= gemfile
    require "bundler/setup"
    require stripper_path
  end

  def default_stage_dir
    File.join(Dir.tmpdir, "mochi-spinel-stage")
  end

  def default_output_path(root)
    File.join(root, "bin", "mochi-spinel")
  end

  def parse_options(argv, root)
    options = {
      stage_dir: default_stage_dir,
      output: default_output_path(root),
      stage_only: false,
      help: false
    }

    parser = OptionParser.new do |opts|
      opts.banner = "Usage: ruby compiler-rb/scripts/build_spinel.rb [options]"
      opts.on("--stage-dir DIR", "Directory to write the Sorbet-stripped Spinel staging tree") do |dir|
        options[:stage_dir] = dir
      end
      opts.on("-o PATH", "--output PATH", "Output binary path for `spin build`") do |path|
        options[:output] = path
      end
      opts.on("--stage-only", "Stage stripped Ruby sources and spinel_main.rb without running `spin build`") do
        options[:stage_only] = true
      end
      opts.on("-h", "--help", "Show this help message") do
        options[:help] = true
      end
    end

    remaining = parser.parse(argv)
    unless remaining.empty?
      raise OptionParser::InvalidArgument, "Unexpected arguments: #{remaining.join(" ")}"
    end

    [options, parser.help]
  end

  def validate_stage_dir!(stage_dir, root)
    expanded_stage = File.expand_path(stage_dir)
    repo_root = File.expand_path("..", root)
    protected_dirs = [
      "/",
      repo_root,
      root,
      File.join(root, "src"),
      File.join(root, "spinel")
    ]
    home_dir = ENV["HOME"]
    protected_dirs << File.expand_path(home_dir) if home_dir && !home_dir.empty?

    protected_dirs.each do |protected_dir|
      if expanded_stage == protected_dir
        raise ArgumentError, "Refusing to use protected directory as --stage-dir: #{expanded_stage}"
      end
    end

    [File.join(root, "src"), File.join(root, "spinel")].each do |source_dir|
      if expanded_stage.start_with?(source_dir + File::SEPARATOR) || source_dir.start_with?(expanded_stage + File::SEPARATOR)
        raise ArgumentError, "Refusing --stage-dir that overlaps #{source_dir}: #{expanded_stage}"
      end
    end

    expanded_stage
  end

  def copy_tree_files(source_root, dest_root)
    return 0 unless File.directory?(source_root)

    copied = 0
    pattern = File.join(source_root, "**", "*")
    Dir.glob(pattern, File::FNM_DOTMATCH).sort.each do |source_path|
      basename = File.basename(source_path)
      next if basename == "." || basename == ".."
      relative_path = source_path.delete_prefix(source_root + File::SEPARATOR)
      dest_path = File.join(dest_root, relative_path)
      if File.directory?(source_path)
        FileUtils.mkdir_p(dest_path)
        next
      end

      FileUtils.mkdir_p(File.dirname(dest_path))

      if block_given?
        yield(source_path, dest_path)
      else
        FileUtils.cp(source_path, dest_path)
      end
      copied += 1
    end
    copied
  end

  def spinel_main_source
    <<~RUBY
      compat_dir = File.expand_path("src/compat", __dir__)
      src_dir = File.expand_path("src", __dir__)
      $LOAD_PATH.unshift(src_dir) unless $LOAD_PATH.include?(src_dir)
      $LOAD_PATH.unshift(compat_dir) unless $LOAD_PATH.include?(compat_dir)

      require "mochi"

      exit Mochi::CLI.run(ARGV)
    RUBY
  end

  def stage!(stage_dir:, root:)
    expanded_stage = validate_stage_dir!(stage_dir, root)
    load_type_stripper!(root)

    FileUtils.rm_rf(expanded_stage)
    FileUtils.mkdir_p(expanded_stage)

    src_root = File.join(root, "src")
    staged_src = File.join(expanded_stage, "src")
    rb_count = 0
    other_count = 0

    copy_tree_files(src_root, staged_src) do |source_path, dest_path|
      if source_path.end_with?(".rb")
        source = File.read(source_path, encoding: "UTF-8")
        stripped = SorbetTypeStripper.strip(source)
        File.binwrite(dest_path, stripped)
        rb_count += 1
      else
        FileUtils.cp(source_path, dest_path)
        other_count += 1
      end
    end

    spinel_root = File.join(root, "spinel")
    staged_spinel = File.join(expanded_stage, "spinel")
    c_count = copy_tree_files(spinel_root, staged_spinel)

    entry_path = File.join(expanded_stage, "spinel_main.rb")
    File.binwrite(entry_path, spinel_main_source)

    {
      stage_dir: expanded_stage,
      entry_path: entry_path,
      rb_count: rb_count,
      other_count: other_count,
      c_count: c_count
    }
  end

  def find_spin_executable(error:)
    override = ENV["SPIN"]
    if override && !override.empty?
      if override.include?(File::SEPARATOR)
        if File.file?(override) && File.executable?(override)
          return File.expand_path(override)
        end

        error.puts("ERROR: SPIN=#{override} is not an executable file.")
        return nil
      end

      found = search_path(override)
      unless found
        error.puts("ERROR: SPIN=#{override} was not found on PATH.")
      end
      return found
    end

    found = search_path("spin")
    unless found
      error.puts("ERROR: 'spin' executable not found on PATH.")
      error.puts("Install matz/spinel so `spin` is on PATH (or set SPIN=/path/to/spin), or re-run with --stage-only.")
    end
    found
  end

  def search_path(name)
    ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).each do |dir|
      next if dir.empty?

      candidate = File.join(dir, name)
      return candidate if File.file?(candidate) && File.executable?(candidate)
    end
    nil
  end

  def invoke_spin_build!(spin_bin:, stage_dir:, output_path:, error:)
    expanded_output = File.expand_path(output_path)
    FileUtils.mkdir_p(File.dirname(expanded_output))

    compat_dir = File.join(stage_dir, "src", "compat")
    src_dir = File.join(stage_dir, "src")
    entry_path = File.join(stage_dir, "spinel_main.rb")
    c_sources = if File.directory?(File.join(stage_dir, "spinel"))
                  Dir.glob(File.join(stage_dir, "spinel", "**", "*.c")).sort
                else
                  []
                end

    cmd = [
      spin_bin,
      "build",
      "-I", compat_dir,
      "-I", src_dir,
      "-o", expanded_output,
      entry_path,
      *c_sources
    ]

    ok = system(*cmd)
    return 0 if ok

    status = $? ? $?.exitstatus : 1
    error.puts("ERROR: `spin build` failed (exit #{status || 1}): #{cmd.join(" ")}")
    status || 1
  end

  def run(argv, output: $stdout, error: $stderr)
    root = compiler_rb_root
    options, help_text = parse_options(argv, root)

    if options[:help]
      output.puts(help_text)
      return 0
    end

    staged = stage!(stage_dir: options[:stage_dir], root: root)
    output.puts(
      "Staged #{staged[:rb_count]} Ruby files, #{staged[:other_count]} asset files, " \
      "and #{staged[:c_count]} C bridge files to #{staged[:stage_dir]}"
    )

    return 0 if options[:stage_only]

    spin_bin = find_spin_executable(error: error)
    return 1 unless spin_bin

    invoke_spin_build!(
      spin_bin: spin_bin,
      stage_dir: staged[:stage_dir],
      output_path: options[:output],
      error: error
    )
  rescue OptionParser::ParseError, ArgumentError => exception
    error.puts("ERROR: #{exception.message}")
    1
  end
end

exit MochiSpinelBuild.run(ARGV) if $PROGRAM_NAME == __FILE__
