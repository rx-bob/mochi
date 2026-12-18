# typed: strict

require "open3"
require "fileutils"
require "pathname"
require "tmpdir"
require "sorbet-runtime"
require_relative "component_source_preparer"
require_relative "../tooling/installation_paths"

module Mochi
  class ProjectTypechecker
    extend T::Sig

    sig { params(root_dir: String).void }
    def initialize(root_dir)
      @root_dir = T.let(File.expand_path(root_dir), String)
    end

    sig { params(output: IO, error: IO).returns(T::Boolean) }
    def typecheck(output: $stdout, error: $stderr)
      files = Dir.glob(File.join(@root_dir, "**", "*.rb"))
      if files.empty?
        error.puts("Error: Cannot run typechecks, no ruby files found in #{@root_dir}")
        return false
      end
      output.puts("Typechecking #{files.length} files...")
      repo_root = resolve_repo_root
      srb = File.join(repo_root, "compiler-rb", "bin", "srb")
      rbi = File.join(repo_root, "compiler-rb", "sorbet", "app_rbi")
      temporary_root = Dir.mktmpdir("mochi-typecheck-")
      begin
        files.each do |file|
          relative = Pathname.new(file).relative_path_from(Pathname.new(@root_dir)).to_s
          destination = File.join(temporary_root, relative)
          FileUtils.mkdir_p(File.dirname(destination))
          File.write(destination, ComponentTypecheckSource.prepare(File.read(file), file))
        end
        stdout, stderr, status = Open3.capture3(srb, "tc", "--no-config", "--dir", temporary_root,
          "--dir", rbi, "--color=never", "--remove-path-prefix", temporary_root, chdir: repo_root)
      ensure
        FileUtils.rm_rf(temporary_root)
      end
      if status.success?
        output.puts("✓ No type errors found!")
        return true
      end
      output.puts("✗ Found errors:")
      message = stderr.empty? ? stdout : stderr
      output.write(message)
      false
    end

    private

    sig { returns(String) }
    def resolve_repo_root
      candidates = T.let([], T::Array[String])
      if ENV.key?("MOCHI_INSTALL_RECORD")
        paths = InstallationPaths.new
        if (recorded_checkout = paths.checkout_root)
          candidates << recorded_checkout
        end
        if (compiler_path = paths.compiler)
          candidates << File.expand_path("../..", compiler_path)
        end
      end
      if (compiler_override = ENV["MOCHI_COMPILER"]) && !compiler_override.empty?
        candidates << File.expand_path("../..", File.expand_path(compiler_override))
      end
      if (current_dir = __dir__)
        candidates << File.expand_path("../../..", current_dir)
      end
      unless $PROGRAM_NAME.empty? || $PROGRAM_NAME == "-e"
        append_ancestor_candidates(candidates, File.dirname(File.expand_path($PROGRAM_NAME)))
      end
      append_ancestor_candidates(candidates, Dir.pwd)

      matched = candidates.uniq.find { |root| sorbet_repo_root?(root) }
      return matched if matched

      raise "Mochi setup: Sorbet executable (compiler-rb/bin/srb) not found; run from a Mochi checkout or set MOCHI_INSTALL_RECORD"
    end

    sig { params(candidates: T::Array[String], start_dir: String).void }
    def append_ancestor_candidates(candidates, start_dir)
      cursor = File.expand_path(start_dir)
      loop do
        candidates << cursor
        parent = File.dirname(cursor)
        break if parent == cursor

        cursor = parent
      end
    end

    sig { params(root: String).returns(T::Boolean) }
    def sorbet_repo_root?(root)
      File.file?(File.join(root, "compiler-rb", "bin", "srb")) &&
        File.directory?(File.join(root, "compiler-rb", "sorbet", "app_rbi"))
    end
  end
end
