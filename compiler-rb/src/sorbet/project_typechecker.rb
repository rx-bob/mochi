# typed: strict

require "open3"
require "fileutils"
require "pathname"
require "tmpdir"
require "sorbet-runtime"
require_relative "component_source_preparer"

module Mochi
  class ProjectTypechecker
    extend T::Sig

    sig { params(root_dir: String).void }
    def initialize(root_dir)
      @root_dir = T.let(File.expand_path(root_dir), String)
    end

    sig { returns(T::Boolean) }
    def typecheck
      files = Dir.glob(File.join(@root_dir, "**", "*.rb"))
      if files.empty?
        $stderr.puts("Error: Cannot run typechecks, no ruby files found in #{@root_dir}")
        return false
      end
      $stdout.puts("Typechecking #{files.length} files...")
      repo_root = File.expand_path("../../..", __dir__)
      srb = File.join(repo_root, "compiler-rb", "bin", "srb")
      rbi = File.join(repo_root, "compiler-rb", "sorbet", "app_rbi")
      stdout, stderr, status = Dir.mktmpdir("mochi-typecheck-") do |temporary_root|
        files.each do |file|
          relative = Pathname.new(file).relative_path_from(Pathname.new(@root_dir)).to_s
          destination = File.join(temporary_root, relative)
          FileUtils.mkdir_p(File.dirname(destination))
          File.write(destination, ComponentTypecheckSource.prepare(File.read(file), file))
        end
        Open3.capture3(srb, "tc", "--no-config", "--dir", temporary_root,
          "--dir", rbi, "--color=never", "--remove-path-prefix", temporary_root, chdir: repo_root)
      end
      if status.success?
        $stdout.puts("✓ No type errors found!")
        return true
      end
      $stdout.puts("✗ Found errors:")
      message = stderr.empty? ? stdout : stderr
      $stdout.write(message)
      false
    end
  end
end
