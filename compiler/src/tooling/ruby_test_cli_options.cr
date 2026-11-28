require "option_parser"
require "./coverage_paths"

# Options for `mochi test`. Registered on the shared top-level parser so the
# command keeps one help text and one unknown/missing-option behavior.
class RubyTestCliOptions
  DEFAULT_BROWSERS = "chromium,firefox,webkit"

  getter browsers : String
  getter test_file : String?
  getter coverage : Bool

  def initialize
    @browsers = DEFAULT_BROWSERS
    @test_file = nil
    @coverage = true
  end

  def register(parser : OptionParser) : Nil
    parser.on("--browsers=BROWSERS", "Browsers for mochi test: chromium,firefox,webkit or all") do |value|
      @browsers = value
    end

    parser.on("--test-file=PATH", "Run one Ruby *_test.rb file relative to the project's test/ directory") do |value|
      @test_file = value
    end

    parser.on("--no-coverage", "Disable behavioral coverage (on by default; writes #{CoveragePaths::ARTIFACT_RELATIVE_PATH})") do
      @coverage = false
    end
  end
end
