# typed: strict

require "sorbet-runtime"
require_relative "building/build_main"
require_relative "building/builder_man"
require_relative "../sorbet/project_typechecker"

module Mochi
  class Typechecker
    extend T::Sig
    sig { params(input_dir: String, output: IO, error: IO).returns(Integer) }
    def typecheck(input_dir, output: $stdout, error: $stderr)
      builder = BuilderMan.new(input_dir)
      begin
        BuildMain.new.prepare_typecheck_tree(builder)
        files = Dir.glob(File.join(builder.ruby_src_dir, "**", "*.rb"))
        if files.empty?
          error.puts("Error: Cannot run typechecks, no ruby files found")
          return 1
        end
      bundle_environment = T.let({
        "BUNDLE_GEMFILE" => nil,
        "BUNDLE_LOCKFILE" => nil,
        "BUNDLE_BIN_PATH" => nil,
        "BUNDLER_SETUP" => nil,
        "BUNDLER_VERSION" => nil,
        "RUBYOPT" => nil,
        "RUBYLIB" => nil,
        "GEM_HOME" => nil,
        "GEM_PATH" => nil
      }, T::Hash[String, T.nilable(String)])
      pid = Process.spawn(bundle_environment, "bundle", "install", chdir: builder.ruby_src_dir,
        out: File::NULL, err: File::NULL)
      _, status = Process.wait2(pid)
      process_status = T.must(status)
      raise "bundle install failed with exit code #{process_status.exitstatus || 1}" unless process_status.success?

        ProjectTypechecker.new(builder.ruby_src_dir).typecheck ? 0 : 1
      ensure
        builder.cleanup
      end
    rescue StandardError => exception
      error.puts("mochi typecheck: #{exception.message}")
      1
    end
  end
end
