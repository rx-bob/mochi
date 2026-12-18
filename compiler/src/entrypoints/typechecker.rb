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

        ProjectTypechecker.new(builder.ruby_src_dir).typecheck(output: output, error: error) ? 0 : 1
      ensure
        builder.cleanup
      end
    rescue StandardError => exception
      error.puts("mochi typecheck: #{exception.message}")
      1
    end
  end
end
