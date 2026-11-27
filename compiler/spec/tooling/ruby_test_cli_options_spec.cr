require "spec"
require "option_parser"
require "../../src/tooling/ruby_test_cli_options"

module RubyTestCliOptionsSpecSupport
  extend self

  def parse(args : Array(String)) : RubyTestCliOptions
    options = RubyTestCliOptions.new
    parser = OptionParser.new
    options.register(parser)
    parser.parse(args)
    options
  end
end

describe RubyTestCliOptions do
  it "enables behavioral coverage by default" do
    options = RubyTestCliOptionsSpecSupport.parse([] of String)

    options.coverage.should be_true
    options.browsers.should eq RubyTestCliOptions::DEFAULT_BROWSERS
    options.test_file.should be_nil
  end

  it "disables coverage for --no-coverage regardless of argument position" do
    RubyTestCliOptionsSpecSupport.parse(["test", "--no-coverage"]).coverage.should be_false
    RubyTestCliOptionsSpecSupport.parse(["--no-coverage", "test"]).coverage.should be_false
    RubyTestCliOptionsSpecSupport.parse(["--no-coverage", "--browsers=chromium"]).coverage.should be_false
  end

  it "keeps browser and test-file selection unchanged" do
    options = RubyTestCliOptionsSpecSupport.parse([
      "test",
      "--browsers=chromium",
      "--test-file=counter_test.rb",
    ])

    options.browsers.should eq "chromium"
    options.test_file.should eq "counter_test.rb"
    options.coverage.should be_true
  end

  it "documents default-on coverage, the artifact path, and the opt-out in help" do
    options = RubyTestCliOptions.new
    parser = OptionParser.new
    options.register(parser)
    help = parser.to_s

    help.should contain("--no-coverage")
    help.should contain("on by default")
    help.should contain("coverage/mochi-coverage.json")
    help.should contain("--browsers=BROWSERS")
    help.should contain("--test-file=PATH")
  end
end
