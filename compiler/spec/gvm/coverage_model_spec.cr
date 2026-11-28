require "spec"
require "file_utils"
require "../../src/entrypoints/building/transpiler"
require "../../src/gvm/coverage_model"

# These progress helpers normally live in src/mochi.cr. Compiler#transpile_component
# only calls them when verbose output is on; keep the spec quiet.
def print_cmp_start_separator(tag_name : String, i : Int32)
end

def print_cmp_end_seperator(tag_name : String, i : Int32)
end

private def coverage_span(line : Int32, column : Int32 = 1) : TemplateSourceSpan
  TemplateSourceSpan.new("lib/coverage_fixture.rb", line, column, line, column + 3, 3)
end

private def coverage_row_fragment(id : Int32, line : Int32) : EachRowFragment
  EachRowFragment.new(
    id,
    "<span></span>",
    [] of EachRowBindingDescriptor,
    [] of EachRowEventDescriptor,
    [] of EachRowTemplate,
    [] of EachRowScope,
    coverage_span(line)
  )
end

private def coverage_fixture_manifest : ComponentManifest
  nested_branch = ConditionalBranchDescriptor.new(
    "<p>Nested</p>",
    [] of BindingDescriptor,
    [EventDescriptor.new([0], "click", "choose", span: coverage_span(26, 9))],
    span: coverage_span(26, 11)
  )
  nested_binding = BindingDescriptor.new(
    9,
    [0],
    "cond",
    "__mochi_bind_9",
    template_text: "nested",
    branches: [nested_branch],
    span: coverage_span(25, 9)
  )
  branch_a = ConditionalBranchDescriptor.new(
    "<p>A</p>",
    [nested_binding],
    [] of EventDescriptor,
    span: coverage_span(25, 3)
  )
  branch_b = ConditionalBranchDescriptor.new(
    "<p>B</p>",
    [] of BindingDescriptor,
    [] of EventDescriptor,
    span: coverage_span(28, 3)
  )
  conditional = BindingDescriptor.new(
    7,
    [0],
    "cond",
    "__mochi_bind_7",
    template_text: "conditional",
    branches: [branch_a, branch_b],
    span: coverage_span(24, 3)
  )

  child_conditional = EachRowConditional.new(
    4,
    ["child[:active]"] of String?,
    [coverage_row_fragment(40, 61), coverage_row_fragment(41, 63)],
    coverage_span(60, 3)
  )
  child_row = EachRowTemplate.new(
    2,
    "@children",
    "child",
    "child_index",
    nil,
    "<span></span>",
    [] of EachRowBindingDescriptor,
    [] of EachRowEventDescriptor,
    [] of EachRowTemplate,
    [EachRowScope.new("child", "child_index")],
    span: coverage_span(52, 3),
    conditionals: [child_conditional]
  )
  row_conditional = EachRowConditional.new(
    3,
    ["item[:active]"] of String?,
    [coverage_row_fragment(30, 55), coverage_row_fragment(31, 57)],
    coverage_span(54, 3)
  )
  root_row = EachRowTemplate.new(
    1,
    "@items",
    "item",
    "index",
    nil,
    "<span></span>",
    [] of EachRowBindingDescriptor,
    [] of EachRowEventDescriptor,
    [child_row],
    [EachRowScope.new("item", "index")],
    span: coverage_span(50, 3),
    conditionals: [row_conditional]
  )
  each_binding = BindingDescriptor.new(
    11,
    [2],
    "each",
    "__mochi_each_1_rows",
    each_rows: root_row
  )

  manifest = ComponentManifest.new(
    "coverage-fixture",
    "CoverageFixture",
    "coverage-fixture.chi",
    "<div></div>",
    "",
    [conditional, each_binding],
    events: [
      EventDescriptor.new([0], "click", "increment", span: coverage_span(20, 5)),
      EventDescriptor.new([1], "click", "increment", span: coverage_span(40, 5)),
    ],
    emits: [
      ComponentEventDescriptor.new("select", [] of EventPayloadDescriptor, "lib/coverage_fixture.rb", 10),
      ComponentEventDescriptor.new("opened", [] of EventPayloadDescriptor, "lib/coverage_fixture.rb", 12),
    ]
  )
  manifest.source_file = "lib/coverage_fixture.rb"
  manifest.source_line = 3
  manifest.method_lines = {"initialize" => 4, "increment" => 20, "choose" => 26}
  manifest
end

private def coverage_reorder_manifest(first_line : Int32, second_line : Int32) : ComponentManifest
  branches = [
    ConditionalBranchDescriptor.new("<p>first</p>", span: coverage_span(first_line, 3)),
    ConditionalBranchDescriptor.new("<p>second</p>", span: coverage_span(second_line, 3)),
  ]
  conditional = BindingDescriptor.new(
    1,
    [0],
    "cond",
    "__mochi_bind_1",
    template_text: "conditional",
    branches: branches,
    span: coverage_span(10, 3)
  )
  manifest = ComponentManifest.new(
    "coverage-reorder",
    "CoverageReorder",
    "coverage-reorder.chi",
    "<div></div>",
    "",
    [conditional]
  )
  manifest.source_file = "lib/coverage_fixture.rb"
  manifest.source_line = 3
  manifest
end

describe MochiCoverage do
  it "emits stable IDs and join fields for every behavioral unit kind" do
    units = MochiCoverage.build(coverage_fixture_manifest)
    units.map(&.id).should eq([
      "component:CoverageFixture#mount",
      "component:CoverageFixture#handler:increment",
      "component:CoverageFixture#handler:choose",
      "component:CoverageFixture#emit:select",
      "component:CoverageFixture#emit:opened",
      "component:CoverageFixture#template:branch:0",
      "component:CoverageFixture#template:branch:1",
      "component:CoverageFixture#template:branch:2",
      "component:CoverageFixture#template:row:0",
      "component:CoverageFixture#template:row:1",
      "component:CoverageFixture#template:row:0:branch:0",
      "component:CoverageFixture#template:row:0:branch:1",
      "component:CoverageFixture#template:row:1:branch:0",
      "component:CoverageFixture#template:row:1:branch:1",
    ])

    units.map(&.kind).should eq([
      MochiCoverage::MOUNT,
      MochiCoverage::HANDLER,
      MochiCoverage::HANDLER,
      MochiCoverage::EMIT,
      MochiCoverage::EMIT,
      MochiCoverage::BRANCH,
      MochiCoverage::BRANCH,
      MochiCoverage::BRANCH,
      MochiCoverage::ROW,
      MochiCoverage::ROW,
      MochiCoverage::ROW_BRANCH,
      MochiCoverage::ROW_BRANCH,
      MochiCoverage::ROW_BRANCH,
      MochiCoverage::ROW_BRANCH,
    ])

    by_id = {} of String => CoverageUnit
    units.each { |unit| by_id[unit.id] = unit }

    mount = by_id["component:CoverageFixture#mount"]
    mount.source.file.should eq("lib/coverage_fixture.rb")
    mount.source.line.should eq(4)

    increment = by_id["component:CoverageFixture#handler:increment"]
    increment.method_name.should eq("increment")
    increment.source.line.should eq(20)

    choose = by_id["component:CoverageFixture#handler:choose"]
    choose.method_name.should eq("choose")
    choose.source.line.should eq(26)

    select_unit = by_id["component:CoverageFixture#emit:select"]
    select_unit.event_name.should eq("select")
    select_unit.source.line.should eq(10)

    first_branch = by_id["component:CoverageFixture#template:branch:0"]
    first_branch.binding_id.should eq(7)
    first_branch.branch_index.should eq(0)
    first_branch.source.line.should eq(25)

    nested_branch = by_id["component:CoverageFixture#template:branch:1"]
    nested_branch.binding_id.should eq(9)
    nested_branch.branch_index.should eq(0)
    nested_branch.source.line.should eq(26)

    second_branch = by_id["component:CoverageFixture#template:branch:2"]
    second_branch.binding_id.should eq(7)
    second_branch.branch_index.should eq(1)
    second_branch.source.line.should eq(28)

    root_row = by_id["component:CoverageFixture#template:row:0"]
    root_row.block_id.should eq(1)
    root_row.source.line.should eq(50)

    child_row = by_id["component:CoverageFixture#template:row:1"]
    child_row.block_id.should eq(2)
    child_row.source.line.should eq(52)

    first_row_branch = by_id["component:CoverageFixture#template:row:0:branch:0"]
    first_row_branch.block_id.should eq(1)
    first_row_branch.conditional_id.should eq(3)
    first_row_branch.branch_index.should eq(0)
    first_row_branch.source.line.should eq(55)

    nested_row_branch = by_id["component:CoverageFixture#template:row:1:branch:1"]
    nested_row_branch.block_id.should eq(2)
    nested_row_branch.conditional_id.should eq(4)
    nested_row_branch.branch_index.should eq(1)
    nested_row_branch.source.line.should eq(63)

    units.each do |unit|
      unit.id.should_not contain("/")
      unit.id.should_not contain(Dir.current)
      unit.source.file.should eq("lib/coverage_fixture.rb")
      unit.source.line.should be > 0
    end
  end

  it "keeps handler IDs stable when an unrelated method is inserted" do
    original = <<-RUBY
class CoverageStable
  @tag_name = "coverage-stable"
  @count = 0

  def html
    %Q{<button onclick="{increment}">+</button>}
  end

  def increment
    @count = @count + 1
  end
end
RUBY
    shifted = <<-RUBY
class CoverageStable
  @tag_name = "coverage-stable"
  @count = 0

  def html
    %Q{<button onclick="{increment}">+</button>}
  end

  def unrelated
    "nothing"
  end

  def increment
    @count = @count + 1
  end
end
RUBY

    path = File.join(Dir.tempdir, "mochi_coverage_stable_#{Random.rand(1_000_000)}.rb")
    begin
      first = Compiler.new.transpile_component(original, 1, path).not_nil!
      second = Compiler.new.transpile_component(shifted, 1, path).not_nil!

      first_handlers = MochiCoverage.build(first.manifest).select { |unit| unit.kind == MochiCoverage::HANDLER }.map(&.id)
      second_handlers = MochiCoverage.build(second.manifest).select { |unit| unit.kind == MochiCoverage::HANDLER }.map(&.id)

      first_handlers.should eq(["component:CoverageStable#handler:increment"])
      second_handlers.should eq(first_handlers)
    ensure
      FileUtils.rm_f(path)
    end
  end

  it "includes a no-argument row handler in the coverage inventory" do
    source = <<-RUBY
class CoverageRowHandler
  @tag_name = "coverage-row-handler"
  @rows = [1]

  def html
    %Q{{each @rows as row}<button onclick="{choose}">{row}</button>{end}}
  end

  def choose
    @rows.length
  end
end
RUBY

    path = File.join(Dir.tempdir, "mochi_coverage_row_handler_#{Random.rand(1_000_000)}.rb")
    begin
      result = Compiler.new.transpile_component(source, 1, path).not_nil!
      handlers = MochiCoverage.build(result.manifest)
        .select { |unit| unit.kind == MochiCoverage::HANDLER }
        .map(&.id)

      handlers.should contain("component:CoverageRowHandler#handler:choose")
    ensure
      FileUtils.rm_f(path)
    end
  end

  it "gives identical conditional arms distinct source spans" do
    source = <<-RUBY
class CoverageDuplicateArms
  @tag_name = "coverage-duplicate-arms"
  @open = true

  def html
    %Q{
      {if @open}
        <span>same</span>
      {else}
        <span>same</span>
      {end}
    }
  end
end
RUBY

    path = File.join(Dir.tempdir, "mochi_coverage_duplicate_arms_#{Random.rand(1_000_000)}.rb")
    begin
      result = Compiler.new.transpile_component(source, 1, path).not_nil!
      branches = MochiCoverage.build(result.manifest)
        .select { |unit| unit.kind == MochiCoverage::BRANCH }
        .map(&.source)

      branches.size.should eq(2)
      branches.map(&.line).uniq.size.should eq(2)
      branches.map { |span| {span.line, span.column} }.uniq.size.should eq(2)
    ensure
      FileUtils.rm_f(path)
    end
  end

  it "changes only reordered conditional arm IDs" do
    first = MochiCoverage.build(coverage_reorder_manifest(20, 30))
    second = MochiCoverage.build(coverage_reorder_manifest(30, 20))

    first.reject { |unit| unit.kind == MochiCoverage::BRANCH }.map(&.id).should eq(
      second.reject { |unit| unit.kind == MochiCoverage::BRANCH }.map(&.id)
    )

    first_by_join = {} of Tuple(Int32, Int32) => String
    first.each do |unit|
      next unless unit.kind == MochiCoverage::BRANCH
      first_by_join[{unit.binding_id.not_nil!, unit.branch_index.not_nil!}] = unit.id
    end
    second_by_join = {} of Tuple(Int32, Int32) => String
    second.each do |unit|
      next unless unit.kind == MochiCoverage::BRANCH
      second_by_join[{unit.binding_id.not_nil!, unit.branch_index.not_nil!}] = unit.id
    end

    first_by_join[{1, 0}].should eq("component:CoverageReorder#template:branch:0")
    first_by_join[{1, 1}].should eq("component:CoverageReorder#template:branch:1")
    second_by_join[{1, 0}].should eq("component:CoverageReorder#template:branch:1")
    second_by_join[{1, 1}].should eq("component:CoverageReorder#template:branch:0")
  end

  it "rejects duplicate coverage IDs with the component and source span" do
    manifest = ComponentManifest.new(
      "duplicate-coverage",
      "DuplicateCoverage",
      "duplicate-coverage.chi",
      "<div></div>",
      "",
      [] of BindingDescriptor,
      emits: [
        ComponentEventDescriptor.new("select", [] of EventPayloadDescriptor, "lib/duplicate_coverage.rb", 10),
        ComponentEventDescriptor.new("select", [] of EventPayloadDescriptor, "lib/duplicate_coverage.rb", 12),
      ]
    )
    manifest.source_file = "lib/duplicate_coverage.rb"
    manifest.source_line = 3

    error = expect_raises(DuplicateCoverageUnitError) do
      MochiCoverage.build(manifest)
    end
    message = error.message.to_s
    message.should contain("DuplicateCoverage")
    message.should contain("component:DuplicateCoverage#emit:select")
    message.should contain("lib/duplicate_coverage.rb:12:1")
  end
end
