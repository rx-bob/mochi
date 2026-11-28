require "spec"
require "json"
require "file_utils"
require "random"
require "http/client"
require "../../src/gvm/mrbc_compiler"
require "../../src/ruby/ruby_rewriter"
require "../../src/batteries/core_battery"
require "../../src/entrypoints/building/transpiler"
require "../../src/entrypoints/building/build_main"
require "../../src/tooling/dev_server"
require "../../src/tooling/installation_paths"

# The inspector is an opt-in development runtime, not a host capability. These
# specs lock the zero-footprint contract: the bundle only carries
# mochi-inspector.js and the inspector_host manifest field when the build asks
# for it, and `mochi dev` adds both without touching the bundle on disk.

INSPECTOR_BUILD_JS = "window.MochiInspector = { attach: function () {}, detach: function () {}, _internals: {} };\n"

# These progress helpers normally live in src/mochi.cr. The specs drive
# BuildMain and the transpiler directly, so they provide quiet stand-ins, as
# compiler/spec/entrypoints/building/transpiler_spec.cr does.
def print_separator
end

def print_cmp_start_separator(tag_name : String, i : Int32)
end

def print_cmp_end_seperator(tag_name : String, i : Int32)
end

INSPECTOR_BUILD_RUBY = <<-RUBY
class InspectorProbe
  def html
    '<div class="probe">probe</div>'
  end
end
RUBY

private def inspector_build_component(dir : String) : MochiComponent
  manifest = ComponentManifest.new(
    "inspector-probe",
    "InspectorProbe",
    "inspector-probe.chi",
    %Q{<div class="probe">probe</div>},
    "",
    [] of BindingDescriptor,
    [] of EventDescriptor
  )
  manifest.source_file = "lib/InspectorProbe.rb"
  manifest.source_line = 1
  source = INSPECTOR_BUILD_RUBY
  MochiComponent.new(
    File.join(dir, "InspectorProbe.rb"),
    "InspectorProbe",
    [] of String,
    source,
    manifest,
    manifest.html_template,
    manifest.css,
    1,
    "lib/InspectorProbe.rb",
    1
  )
end

# A stand-in mrbc keeps this spec independent of a built mruby: the component
# still travels through RiteVerifier with a real minimal RITE record.
private def write_inspector_fake_mrbc(path : String)
  fixture = File.expand_path("../fixtures/gvm/minimal.mrb", __DIR__)
  script = <<-SH
#!/bin/sh
out=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2;;
    *) shift;;
  esac
done
cp "#{fixture}" "$out"
SH

  File.write(path, script)
  File.chmod(path, File::Permissions.new(0o755))
end

# Real (stub) runtime files keep the build warning list empty so the spec can
# assert that a missing inspector runtime is advisory rather than fatal.
private def write_inspector_runtime_stubs(dir : String) : NamedTuple(wasm: String, js: String, loader: String)
  wasm = File.join(dir, "stub.wasm")
  File.write(wasm, "\0asm\x01\0\0\0")
  File.write(wasm.sub(/\.wasm\z/, ".capacity.json"), CapacityConfig.default.profile_json)
  js = File.join(dir, "stub-gvm.js")
  File.write(js, "var MochiModule = {};")
  loader = File.join(dir, "stub-loader.js")
  File.write(loader, "var MANIFEST_SCHEMA_VERSION = 3;")
  {wasm: wasm, js: js, loader: loader}
end

private def http_get_with_retry(url : String) : HTTP::Client::Response
  deadline = Time.instant + 5.seconds
  loop do
    begin
      return HTTP::Client.get(url)
    rescue
      raise "dev server did not accept connections at #{url}" if Time.instant > deadline
      sleep 10.milliseconds
    end
  end
end

describe MrbcCompiler do
  it "copies mochi-inspector.js and advertises inspector_host only when the inspector is requested" do
    dir = File.join(Dir.tempdir, "mochi_inspector_build_spec_#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)

    begin
      mrbc = File.join(dir, "fake_mrbc")
      write_inspector_fake_mrbc(mrbc)
      stubs = write_inspector_runtime_stubs(dir)
      inspector_source = File.join(dir, "mochi-inspector-runtime.js")
      File.write(inspector_source, INSPECTOR_BUILD_JS)
      component = inspector_build_component(dir)
      output = File.join(dir, "out")
      compiler = MrbcCompiler.new(
        mrbc_path: mrbc,
        wasm_source: stubs[:wasm],
        js_source: stubs[:js],
        loader_source: stubs[:loader],
        inspector: true,
        inspector_host_source: inspector_source
      )

      compiler.compile([component], output)

      copied = File.join(output, "mochi-inspector.js")
      File.exists?(copied).should be_true
      File.read(copied).should eq(INSPECTOR_BUILD_JS)
      compiler.inspector_host_path.should eq(copied)
      compiler.advisory_warnings.should be_empty
      compiler.warnings.should be_empty
      compiler.validate_emitted_resources!

      manifest = JSON.parse(File.read(File.join(output, "mochi-manifest.json")))
      manifest["schema_version"].as_i.should eq(3)
      manifest["inspector_host"].as_s.should eq("mochi-inspector.js")
      # The inspector is not a host capability and owns no dependency closure.
      manifest["capabilities"]?.should be_nil
      manifest["format_host"]?.should be_nil
      compiler.host_adapter_paths.should be_empty
      manifest["entry_packages"].as_a.map(&.as_s).should eq(["component:inspector-probe"])
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "deletes a stale mochi-inspector.js and omits inspector_host without the flag" do
    dir = File.join(Dir.tempdir, "mochi_inspector_stale_spec_#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)

    begin
      mrbc = File.join(dir, "fake_mrbc")
      write_inspector_fake_mrbc(mrbc)
      stubs = write_inspector_runtime_stubs(dir)
      inspector_source = File.join(dir, "mochi-inspector-runtime.js")
      File.write(inspector_source, INSPECTOR_BUILD_JS)
      component = inspector_build_component(dir)
      output = File.join(dir, "out")
      dev_build = MrbcCompiler.new(
        mrbc_path: mrbc,
        wasm_source: stubs[:wasm],
        js_source: stubs[:js],
        loader_source: stubs[:loader],
        inspector: true,
        inspector_host_source: inspector_source
      )
      dev_build.compile([component], output)
      File.exists?(File.join(output, "mochi-inspector.js")).should be_true

      release_build = MrbcCompiler.new(
        mrbc_path: mrbc,
        wasm_source: stubs[:wasm],
        js_source: stubs[:js],
        loader_source: stubs[:loader],
        inspector_host_source: inspector_source
      )
      release_build.compile([component], output)

      File.exists?(File.join(output, "mochi-inspector.js")).should be_false
      release_build.inspector_host_path.should be_nil
      release_build.warnings.should be_empty
      release_manifest = JSON.parse(File.read(File.join(output, "mochi-manifest.json")))
      release_manifest["inspector_host"]?.should be_nil
      release_manifest["schema_version"].as_i.should eq(3)
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "warns and keeps the build successful when no inspector runtime resolves" do
    dir = File.join(Dir.tempdir, "mochi_inspector_missing_spec_#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)

    # A stale installation-record entry is the "not found" case: the optional
    # development runtime must never make a build fail.
    record = File.join(dir, "install.json")
    File.write(record, JSON.build do |json|
      json.object do
        json.field "schema_version", 1
        json.field "host_adapters" do
          json.object { json.field "mochi-inspector.js", File.join(dir, "gone", "mochi-inspector.js") }
        end
      end
    end)

    begin
      mrbc = File.join(dir, "fake_mrbc")
      write_inspector_fake_mrbc(mrbc)
      stubs = write_inspector_runtime_stubs(dir)
      component = inspector_build_component(dir)
      output = File.join(dir, "out")
      # Injected paths use an empty development root so this example cannot see
      # the checkout's own runtime/mochi-inspector.js. An explicit nil source
      # keeps an ambient MOCHI_INSPECTOR_HOST out of the result.
      empty_checkout = File.join(dir, "empty-checkout")
      FileUtils.mkdir_p(empty_checkout)
      paths = InstallationPaths.new(
        {"MOCHI_INSTALL_RECORD" => record},
        empty_checkout
      )
      compiler = MrbcCompiler.new(
        mrbc_path: mrbc,
        wasm_source: stubs[:wasm],
        js_source: stubs[:js],
        loader_source: stubs[:loader],
        inspector: true,
        inspector_host_source: nil,
        installation_paths: paths
      )

      compiler.compile([component], output)

      compiler.validate_emitted_resources!
      compiler.warnings.should be_empty
      compiler.inspector_host_path.should be_nil
      compiler.advisory_warnings.size.should eq(1)
      compiler.advisory_warnings.first.should contain("MOCHI_INSPECTOR_HOST")
      File.exists?(File.join(output, "mochi-inspector.js")).should be_false
      manifest = JSON.parse(File.read(File.join(output, "mochi-manifest.json")))
      manifest["inspector_host"]?.should be_nil
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "stops the build when an explicit inspector runtime is missing" do
    dir = File.join(Dir.tempdir, "mochi_inspector_explicit_missing_spec_#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)

    begin
      mrbc = File.join(dir, "fake_mrbc")
      write_inspector_fake_mrbc(mrbc)
      stubs = write_inspector_runtime_stubs(dir)
      component = inspector_build_component(dir)
      output = File.join(dir, "out")
      compiler = MrbcCompiler.new(
        mrbc_path: mrbc,
        wasm_source: stubs[:wasm],
        js_source: stubs[:js],
        loader_source: stubs[:loader],
        inspector: true,
        inspector_host_source: File.join(dir, "missing-inspector.js")
      )

      error = expect_raises(Exception, /explicit inspector runtime not found/) do
        compiler.compile([component], output)
      end
      error.message.to_s.should contain("MOCHI_INSPECTOR_HOST")
      # Validated before the output directory is written.
      File.exists?(File.join(output, "mochi-manifest.json")).should be_false
      File.exists?(File.join(output, "components")).should be_false
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end

describe InstallationPaths do
  it "resolves the inspector host from the environment before the install record and development root" do
    root = File.join(Dir.tempdir, "mochi inspector paths #{Random.rand(1_000_000)}")
    checkout = File.join(root, "checkout")
    dev_runtime = File.join(checkout, "runtime", "mochi-inspector.js")
    record_path = File.join(root, "prefix", "share", "mochi", "install.json")
    record_host = File.join(root, "record inspector.js")
    env_host = File.join(root, "env inspector.js")
    [dev_runtime, record_host, env_host].each do |path|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "// inspector")
    end
    FileUtils.mkdir_p(File.dirname(record_path))
    File.write(record_path, JSON.build do |json|
      json.object do
        json.field "schema_version", 1
        json.field "host_adapters" do
          json.object { json.field "mochi-inspector.js", record_host }
        end
      end
    end)

    begin
      InstallationPaths.new(
        {"MOCHI_INSTALL_RECORD" => record_path, "MOCHI_INSPECTOR_HOST" => env_host},
        checkout
      ).inspector_host.should eq(env_host)

      InstallationPaths.new({"MOCHI_INSTALL_RECORD" => record_path}, checkout)
        .inspector_host.should eq(record_host)

      File.delete(record_path)
      InstallationPaths.new({} of String => String, checkout).inspector_host.should eq(dev_runtime)

      File.delete(dev_runtime)
      InstallationPaths.new({} of String => String, checkout).inspector_host.should be_nil
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "rejects an explicit inspector override that points at a missing file" do
    root = File.join(Dir.tempdir, "mochi inspector override #{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(File.join(root, "runtime"))
    paths = InstallationPaths.new({"MOCHI_INSPECTOR_HOST" => File.join(root, "missing.js")}, root)

    begin
      expect_raises(Exception, /MOCHI_INSPECTOR_HOST points to missing file/) { paths.inspector_host }
      expect_raises(Exception, /MOCHI_INSPECTOR_HOST points to missing file/) { paths.validate_inspector_host! }
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "treats a stale install-record inspector path as not found instead of failing" do
    root = File.join(Dir.tempdir, "mochi inspector stale record #{Random.rand(1_000_000)}")
    checkout = File.join(root, "checkout")
    dev_runtime = File.join(checkout, "runtime", "mochi-inspector.js")
    FileUtils.mkdir_p(File.dirname(dev_runtime))
    File.write(dev_runtime, "// inspector")
    record_path = File.join(root, "prefix", "share", "mochi", "install.json")
    FileUtils.mkdir_p(File.dirname(record_path))
    File.write(record_path, JSON.build do |json|
      json.object do
        json.field "schema_version", 1
        json.field "host_adapters" do
          json.object do
            json.field "mochi-inspector.js", File.join(root, "gone", "mochi-inspector.js")
            json.field "mochi-format.js", File.join(root, "gone", "mochi-format.js")
          end
        end
      end
    end)

    begin
      paths = InstallationPaths.new({"MOCHI_INSTALL_RECORD" => record_path}, checkout)
      # No explicit override, so early validation has nothing to reject.
      paths.validate_inspector_host!
      # The optional development runtime falls back to the development root.
      paths.inspector_host.should eq(dev_runtime)

      File.delete(dev_runtime)
      paths.inspector_host.should be_nil

      # Required capability adapters still stop on a stale record.
      expect_raises(Exception, /installation record host adapter 'mochi-format.js' points to missing file/) do
        paths.host_adapter("mochi-format.js")
      end
    ensure
      FileUtils.rm_rf(root)
    end
  end
end

describe DevServer do
  it "advertises and serves the development inspector without rewriting the bundle" do
    root = File.join(Dir.tempdir, "mochi inspector dev server #{Random.rand(1_000_000)}")
    dist = File.join(root, "dist")
    FileUtils.mkdir_p(dist)
    manifest_path = File.join(dist, "mochi-manifest.json")
    manifest_text = %({"schema_version":3,"components":[]})
    File.write(manifest_path, manifest_text)
    inspector_source = File.join(root, "runtime", "mochi-inspector.js")
    FileUtils.mkdir_p(File.dirname(inspector_source))
    File.write(inspector_source, INSPECTOR_BUILD_JS)

    server = nil
    begin
      paths = InstallationPaths.new({"MOCHI_INSPECTOR_HOST" => inspector_source}, File.join(root, "checkout"))
      server = DevServer.new(paths).build_server(dist)
      address = server.bind_tcp("127.0.0.1", 0)
      base_url = "http://127.0.0.1:#{address.port}"
      spawn { server.not_nil!.listen }

      manifest_response = http_get_with_retry("#{base_url}/mochi-manifest.json")
      manifest_response.status.success?.should be_true
      manifest_response.content_type.should eq("application/json")
      served = JSON.parse(manifest_response.body)
      served["schema_version"].as_i.should eq(3)
      served["inspector_host"].as_s.should eq("mochi-inspector.js")

      # The bundle on disk stays exactly as built: no new file, no edit.
      File.read(manifest_path).should eq(manifest_text)
      File.exists?(File.join(dist, "mochi-inspector.js")).should be_false

      runtime_response = http_get_with_retry("#{base_url}/mochi-inspector.js")
      runtime_response.status.success?.should be_true
      runtime_response.content_type.should eq("application/javascript")
      runtime_response.body.should eq(INSPECTOR_BUILD_JS)

      # A bundle-local inspector wins over the installed development runtime.
      File.write(File.join(dist, "mochi-inspector.js"), "// bundled inspector\n")
      bundled_response = http_get_with_retry("#{base_url}/mochi-inspector.js")
      bundled_response.body.should eq("// bundled inspector\n")

      # Serving the manifest must not remove the bundle copy either.
      File.exists?(File.join(dist, "mochi-inspector.js")).should be_true
      File.read(manifest_path).should eq(manifest_text)
    ensure
      server.try(&.close)
      FileUtils.rm_rf(root)
    end
  end

  it "leaves the manifest body untouched when no inspector runtime is available" do
    root = File.join(Dir.tempdir, "mochi inspector dev server none #{Random.rand(1_000_000)}")
    FileUtils.mkdir_p(File.join(root, "checkout", "runtime"))
    manifest_text = %({"schema_version":3,"inspector_host":"custom-inspector.js"})

    begin
      paths = InstallationPaths.new({} of String => String, File.join(root, "checkout"))
      dev = DevServer.new(paths)
      dev.inspector_host.should be_nil
      dev.manifest_response_body(%({"schema_version":3})).should eq(%({"schema_version":3}))
      dev.manifest_response_body(manifest_text).should eq(manifest_text)
      dev.manifest_response_body("not json").should eq("not json")
    ensure
      FileUtils.rm_rf(root)
    end
  end
end

# The OptionParser line that sets `with_inspector` is a one-line pass-through
# exercised by every real CLI build and by the manual dev -> production
# invariant proof; spawning the installed `./compiler/mochi` from `crystal spec`
# would depend on a prebuilt, possibly stale binary. What the flag feeds is the
# BuildMain -> Compiler -> MrbcCompiler handoff, which these examples lock
# against freshly compiled code whenever the build resources are present.
private def inspector_build_available? : Bool
  paths = InstallationPaths.new
  compiler = paths.compiler
  mrbc = paths.mrbc
  wasm = paths.wasm
  js = paths.js
  loader = paths.loader
  return false unless compiler && mrbc && wasm && js && loader
  return false unless File.executable?(compiler) && File.executable?(mrbc)
  File.file?(wasm.sub(/\.wasm\z/, ".capacity.json"))
rescue
  false
end

INSPECTOR_BUILD_PROJECT_SOURCE = <<-RUBY
class InspectorProbe
  @tag_name = "inspector-probe"

  def initialize
    @label = "probe"
  end

  def html
    %Q{<div class="probe">{@label}</div>}
  end
end
RUBY

if inspector_build_available?
  describe BuildMain do
    it "threads the inspector build flag into an emitted bundle" do
      root = File.join(Dir.tempdir, "mochi inspector build main #{Random.rand(1_000_000)}")
      project = File.join(root, "project")
      output = File.join(root, "dist")
      FileUtils.mkdir_p(File.join(project, "lib"))
      File.write(File.join(project, "index.html"), "<!doctype html><html><body><inspector-probe></inspector-probe></body></html>\n")
      File.write(File.join(project, "lib", "InspectorProbe.rb"), INSPECTOR_BUILD_PROJECT_SOURCE)
      inspector_source = File.join(root, "mochi-inspector.js")
      File.write(inspector_source, INSPECTOR_BUILD_JS)
      previous = ENV["MOCHI_INSPECTOR_HOST"]?
      ENV["MOCHI_INSPECTOR_HOST"] = inspector_source

      begin
        BuildMain.new.build(project, output, false, false, inspector: true)
        File.exists?(File.join(output, "mochi-inspector.js")).should be_true
        dev_manifest = JSON.parse(File.read(File.join(output, "mochi-manifest.json")))
        dev_manifest["inspector_host"].as_s.should eq("mochi-inspector.js")

        BuildMain.new.build(project, output, false, false)
        File.exists?(File.join(output, "mochi-inspector.js")).should be_false
        release_manifest = JSON.parse(File.read(File.join(output, "mochi-manifest.json")))
        release_manifest["inspector_host"]?.should be_nil
      ensure
        if previous
          ENV["MOCHI_INSPECTOR_HOST"] = previous
        else
          ENV.delete("MOCHI_INSPECTOR_HOST")
        end
        FileUtils.rm_rf(root)
      end
    end
  end
end
