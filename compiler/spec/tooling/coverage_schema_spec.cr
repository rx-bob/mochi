require "spec"
require "../../src/gvm/mrbc_compiler"
require "../../src/gvm/package_graph"
require "../../src/tooling/coverage_paths"

describe "coverage helper schema constants" do
  it "keeps the embedded helper aligned with the compiler schema versions" do
    source = File.read(File.expand_path("../../../e2e/mochi_coverage.cjs", __DIR__))

    source.should contain("const MANIFEST_SCHEMA_VERSION = #{MochiPackaging::SCHEMA_VERSION};")
    source.should contain("const COVERAGE_SCHEMA_VERSION = #{MrbcCompiler::COVERAGE_SCHEMA_VERSION};")
  end

  it "keeps one canonical artifact path for the CLI and browser runner" do
    CoveragePaths::ARTIFACT_RELATIVE_PATH.should eq("coverage/mochi-coverage.json")
    runner = File.read(File.expand_path("../../../compiler/src/tooling/ruby_test_runner.cr", __DIR__))
    runner.should contain("CoveragePaths::ARTIFACT_RELATIVE_PATH")
    runner.should_not contain(%("coverage", "mochi-coverage.json"))
  end
end
