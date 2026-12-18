# typed: strict

require "optparse"
require "sorbet-runtime"

module Mochi
  class RubyTestCliOptions
    extend T::Sig
    DEFAULT_BROWSERS = T.let("chromium,firefox,webkit", String)

    sig { returns(String) }; attr_reader :browsers
    sig { returns(T.nilable(String)) }; attr_reader :test_file
    sig { returns(T::Boolean) }; attr_reader :coverage

    sig { void }
    def initialize
      @browsers = T.let(DEFAULT_BROWSERS, String)
      @test_file = T.let(nil, T.nilable(String))
      @coverage = T.let(true, T::Boolean)
    end

    sig { params(parser: OptionParser).void }
    def register(parser)
      parser.on("--browsers=BROWSERS", "Browsers for mochi test: chromium,firefox,webkit or all") do |value|
        @browsers = value
      end
      parser.on("--test-file=PATH", "Run one Ruby *_test.rb file relative to the project's test/ directory") do |path|
        @test_file = path
      end
      parser.on("--no-coverage", "Disable behavioral coverage (on by default; writes coverage/mochi-coverage.json)") do
        @coverage = false
      end
    end
  end
end
