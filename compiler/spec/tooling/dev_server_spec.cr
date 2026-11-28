require "spec"
require "file_utils"
require "../../src/tooling/dev_server"

describe DevServer do
  it "serves WebAssembly with the streaming compilation media type" do
    DevServer.new.get_content_type("mochi-gvm.wasm").should eq("application/wasm")
  end

  it "keeps request paths inside the served root" do
    server = DevServer.new
    root = File.join(Dir.tempdir, "mochi_dev_root_spec")
    FileUtils.mkdir_p(File.join(root, "components"))
    File.write(File.join(root, "components", "app.chi"), "bytecode")

    begin
      server.resolve_served_path(root, "/components/app.chi").should eq(File.join(root, "components", "app.chi"))
      server.resolve_served_path(root, "/../secret.txt").should be_nil
      server.resolve_served_path(root, "/components/../../secret.txt").should be_nil
      server.resolve_served_path(root, "/").should eq(File.expand_path(root))
    ensure
      FileUtils.rm_rf(root)
    end
  end
end
