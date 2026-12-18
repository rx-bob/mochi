# typed: strict

require "digest"
require "json"
require "sorbet-runtime"
require "pathname"
require_relative "../gvm/capacity_config"

module Mochi
  # Resolves development and installed resources with explicit overrides first.
  class InstallationPaths
    extend T::Sig
    RECORD_SCHEMA_VERSION = T.let(1, Integer)
    MANIFEST_SCHEMA = T.let(3, Integer)

    sig { params(environment: T::Hash[String, String], development_root: T.nilable(String)).void }
    def initialize(environment: ENV.to_h, development_root: nil)
      @environment = T.let(environment, T::Hash[String, String])
      @record_path = T.let(nil, T.nilable(String))
      @record = T.let(nil, T.nilable(T::Hash[String, T.untyped]))
      @record_path = @environment["MOCHI_INSTALL_RECORD"]
      @record = read_record(@record_path)
      @development_root = T.let(resolve_development_root(development_root), String)
    end

    sig { returns(String) }
    attr_reader :development_root

    sig { returns(T.nilable(String)) }
    def checkout_root
      if (recorded = record_value("checkout_root"))
        return validate_path(recorded, "installation record 'checkout_root'", false, true, relative_to_record: true)
      end
      nil
    end

    sig { returns(T.nilable(String)) }
    def gvm_root
      resolve("MOCHI_GVM_DIR", "gvm_root", [File.join(@development_root, "mochi-gvm")], directory: true)
    end

    sig { returns(T.nilable(String)) }
    def mrbc
      defaults = [
        File.join(@development_root, "build_wasm/mruby/src/build/mochi-v2-host/bin/mrbc"),
        File.join(@development_root, "build_wasm/mruby/src/build/host/bin/mrbc")
      ]
      if (root = gvm_root)
        defaults.concat([File.join(root, "build_wasm/mruby/src/build/mochi-v2-host/bin/mrbc"), File.join(root, "build_wasm/mruby/src/build/host/bin/mrbc")])
      end
      resolve("MRBC", "mrbc", defaults, executable: true)
    end

    sig { returns(T.nilable(String)) }
    def compiler
      resolve("MOCHI_COMPILER", "compiler", [File.join(@development_root, "compiler/mochi")], executable: true)
    end

    sig { returns(T.nilable(String)) }
    def wasm
      root = gvm_root
      defaults = root ? [File.join(root, "dist/mochi-gvm.wasm")] : []
      resolve("MOCHI_GVM_WASM", "gvm_wasm", defaults)
    end

    sig { returns(T.nilable(String)) }
    def js
      if @environment.key?("MOCHI_GVM_JS")
        return resolve("MOCHI_GVM_JS", "gvm_js", js_defaults)
      end
      if (wasm_override = @environment["MOCHI_GVM_WASM"])
        sibling = wasm_override.sub(/\.wasm\z/, ".js")
        return File.expand_path(sibling) if File.file?(sibling)
        raise setup_error("MOCHI_GVM_WASM override has no sibling runtime JS at #{sibling}; set MOCHI_GVM_JS to the matching file")
      end
      resolve("MOCHI_GVM_JS", "gvm_js", js_defaults)
    end

    sig { returns(T.nilable(String)) }
    def loader = resolve("MOCHI_LOADER", "loader", [File.join(@development_root, "runtime/mochi-loader.js")])

    sig { returns(T.nilable(String)) }
    def format_host = host_adapter("mochi-format.js")

    sig { returns(T.nilable(String)) }
    def inspector_host = host_adapter("mochi-inspector.js", optional: true)

    sig { params(host: String, optional: T::Boolean).returns(T.nilable(String)) }
    def host_adapter(host, optional: false)
      basename = File.basename(host)
      env_key = if basename == "mochi-format.js"
                  "MOCHI_FORMAT_HOST"
                elsif basename == "mochi-inspector.js"
                  "MOCHI_INSPECTOR_HOST"
                else
                  "MOCHI_HOST_ADAPTER_#{basename.upcase.gsub(/[^A-Z0-9]/, "_")}"
                end
      if (override = @environment[env_key])
        return validate_path(override, env_key, false, false)
      end

      if (recorded = recorded_host_adapter(basename))
        if optional
          expanded = expand_record_path(recorded)
          return expanded if File.file?(expanded)
        else
          return validate_path(recorded, "installation record host adapter '#{basename}'", false, false,
            relative_to_record: true)
        end
      end

      resolve(env_key, "", [File.join(@development_root, "runtime", basename)])
    end

    sig { void }
    def validate_inspector_host!
      override = @environment["MOCHI_INSPECTOR_HOST"]
      validate_path(override, "MOCHI_INSPECTOR_HOST", false, false) if override
    end

    sig { params(hosts: T::Array[String]).void }
    def validate_runtime_artifacts!(hosts = [])
      validate_build_resources!
      hosts.each do |host|
        basename = File.basename(host)
        env_key = basename == "mochi-format.js" ? "MOCHI_FORMAT_HOST" :
          basename == "mochi-inspector.js" ? "MOCHI_INSPECTOR_HOST" :
            "MOCHI_HOST_ADAPTER_#{basename.upcase.gsub(/[^A-Z0-9]/, "_")}"
        host_adapter(host) || raise(setup_error("host adapter '#{host}' missing; set #{env_key} or rerun `task install`"))
      end
    end

    sig { returns(T.nilable(String)) }
    def playwright_node_modules
      resolve("MOCHI_E2E_NODE_MODULES", "playwright_node_modules", [File.join(@development_root, "e2e/node_modules")], directory: true)
    end

    sig { returns(String) }
    def required_test_dependencies!
      playwright_node_modules || raise(setup_error("Playwright dependencies not found; run `npm ci` in the Mochi development checkout or set MOCHI_E2E_NODE_MODULES"))
    end

    sig { params(node_modules: String).void }
    def validate_test_dependencies!(node_modules)
      unless File.file?(File.join(node_modules, "playwright/package.json"))
        raise setup_error("Playwright package missing from #{node_modules}; run `npm ci` in the Mochi development checkout or set MOCHI_E2E_NODE_MODULES")
      end
      raise setup_error("Node.js is not on PATH; install Node.js before running `mochi test`") unless executable_on_path?("node")
    end

    sig { void }
    def validate_build_resources!
      compiler_path = compiler || raise(setup_error("compiler resource not found; run `task build` or `task install`"))
      mrbc_path = mrbc || raise(setup_error("mrbc not found; set MRBC or run `task install`"))
      wasm_path = resolve("MOCHI_GVM_WASM", "gvm_wasm", [gvm_root && File.join(T.must(gvm_root), "dist/mochi-gvm.wasm"), File.join(@development_root, "build_gvm/mochi-gvm.wasm")].compact)
      js_path = js || raise(setup_error("required runtime JS not found; set MOCHI_GVM_JS or run `task install`"))
      loader_path = loader || raise(setup_error("required resource 'loader' not found; set MOCHI_LOADER or run `task install`"))
      wasm_path ||= raise(setup_error("required resource 'gvm_wasm' not found; set MOCHI_GVM_WASM or run `task install`"))
      bytes = File.binread(wasm_path)
      raise setup_error("#{wasm_path} is not a WebAssembly runtime; rebuild GVM with `task gvm:wasm`") unless bytes.bytesize >= 8 && bytes.start_with?("\0asm".b)
      validate_capacity_profile!(wasm_path)
      runtime_js = File.read(js_path)
      raise setup_error("#{js_path} is empty; rebuild GVM with `task gvm:wasm`") if runtime_js.empty?
      raise setup_error("#{js_path} is not Mochi's GVM JavaScript runtime; rebuild with `task gvm:wasm`") unless runtime_js.include?("MochiModule")
      raise setup_error("#{loader_path} does not support bundle schema #{MANIFEST_SCHEMA}; update Mochi runtime resources") unless self.class.loader_supports_schema?(File.read(loader_path), MANIFEST_SCHEMA)
      validate_record_identity!([compiler_path, wasm_path, js_path])
    end

    private

    sig { returns(T::Array[String]) }
    def js_defaults
      root = gvm_root
      root ? [File.join(root, "dist/mochi-gvm.js")] : []
    end

    sig { params(environment_key: String, record_key: String, defaults: T::Array[String], executable: T::Boolean, directory: T::Boolean).returns(T.nilable(String)) }
    def resolve(environment_key, record_key, defaults, executable: false, directory: false)
      if (override = @environment[environment_key])
        return validate_path(override, environment_key, executable, directory)
      end
      if !record_key.empty? && (value = record_value(record_key))
        return validate_path(value, "installation record '#{record_key}'", executable, directory, relative_to_record: true)
      end
      defaults.each { |path| return File.expand_path(path) if valid_path?(path, executable, directory) }
      nil
    end

    sig { params(path: String, source: String, executable: T::Boolean, directory: T::Boolean, relative_to_record: T::Boolean).returns(String) }
    def validate_path(path, source, executable, directory, relative_to_record: false)
      record_path = @record_path
      expanded = if relative_to_record && !Pathname.new(path).absolute? && record_path
                   File.expand_path(path, File.dirname(record_path))
                 else
                   File.expand_path(path)
                 end
      return expanded if valid_path?(expanded, executable, directory)
      expected = executable ? "executable file" : directory ? "directory" : "file"
      detail = executable ? " (check execute permission)" : ""
      raise setup_error("#{source} points to missing #{expected} #{expanded}#{detail}; correct the override or rerun `task install`")
    end

    sig { params(path: String).returns(String) }
    def expand_record_path(path)
      record_path = @record_path
      if !Pathname.new(path).absolute? && record_path
        File.expand_path(path, File.dirname(record_path))
      else
        File.expand_path(path)
      end
    end

    sig { params(path: String, executable: T::Boolean, directory: T::Boolean).returns(T::Boolean) }
    def valid_path?(path, executable, directory)
      return File.directory?(path) if directory
      File.file?(path) && (!executable || owner_executable?(path))
    end

    sig { params(path: String).returns(T::Boolean) }
    def owner_executable?(path)
      (File.stat(path).mode & 0o100) != 0
    rescue SystemCallError
      false
    end

    sig { params(name: String).returns(T::Boolean) }
    def executable_on_path?(name)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? { |directory| File.executable?(File.join(directory, name)) }
    end

    sig { params(path: T.nilable(String)).returns(T.nilable(T::Hash[String, T.untyped])) }
    def read_record(path)
      return nil unless path
      expanded = File.expand_path(path)
      raise setup_error("MOCHI_INSTALL_RECORD points to missing file #{expanded}; reinstall with `task install`") unless File.file?(expanded)
      parsed = JSON.parse(File.read(expanded))
      unless parsed.is_a?(Hash)
        raise setup_error("invalid installation record #{expanded}: expected an object; rerun `task install`")
      end
      version = parsed["schema_version"]
      unless version == RECORD_SCHEMA_VERSION
        raise setup_error("installation record #{expanded} uses schema #{version || "unknown"}; rerun `task install`")
      end
      @record_path = expanded
      parsed
    rescue JSON::ParserError => error
      raise setup_error("invalid installation record #{expanded}: #{error.message}; rerun `task install`")
    end

    sig { params(key: String).returns(T.nilable(String)) }
    def record_value(key)
      value = @record && @record[key]
      return nil if value.nil?
      return value.to_s if value.is_a?(String)

      raise setup_error("installation record #{@record_path} has invalid '#{key}' path; rerun `task install`")
    end

    sig { params(host: String).returns(T.nilable(String)) }
    def recorded_host_adapter(host)
      adapters = @record && @record["host_adapters"]
      return nil if adapters.nil?
      unless adapters.is_a?(Hash)
        raise setup_error("installation record #{@record_path} has invalid host adapter '#{host}'; rerun `task install`")
      end
      value = adapters[host]
      return nil if value.nil?
      return value.to_s if value.is_a?(String)

      raise setup_error("installation record #{@record_path} has invalid host adapter '#{host}'; rerun `task install`")
    end

    sig { params(wasm_path: String).void }
    def validate_capacity_profile!(wasm_path)
      profile_path = wasm_path.sub(/\.wasm\z/, ".capacity.json")
      raise setup_error("capacity profile metadata missing beside #{wasm_path}; rebuild GVM with `task gvm:wasm`") unless File.file?(profile_path)
      actual = JSON.parse(File.read(profile_path))
      return if actual == JSON.parse(CapacityConfig.default.profile_json)
      fingerprint = actual.is_a?(Hash) ? actual.fetch("fingerprint", "invalid") : "invalid"
      raise setup_error("default GVM capacity profile mismatch (expected #{CapacityConfig.default.fingerprint}, actual #{fingerprint}); rebuild and reinstall matching Mochi runtime artifacts")
    rescue JSON::ParserError => error
      raise setup_error("invalid capacity profile metadata at #{profile_path}: #{error.message}")
    end

    sig { params(paths: [String, String, String]).void }
    def validate_record_identity!(paths)
      return unless @record
      unless record_value("owner") == "mochi-development-install"
        raise setup_error("installation record owner is missing or invalid; reinstall with `task install`")
      end
      runtime_profile = record_value("runtime_profile")
      unless runtime_profile == "default"
        raise setup_error("installed runtime profile '#{runtime_profile || "missing"}' is not supported by this compiler; rebuild and reinstall matching Mochi runtime artifacts")
      end
      expected_fingerprint = record_value("capacity_fingerprint")
      unless expected_fingerprint == CapacityConfig.default.fingerprint
        raise setup_error("installed capacity fingerprint #{expected_fingerprint} does not match the default compiler profile; run `task install:update`")
      end
      schema = @record["manifest_schema"]
      unless schema == MANIFEST_SCHEMA
        raise setup_error("installed compiler/runtime manifest schema #{schema || "missing"} does not match #{MANIFEST_SCHEMA}; run `task build` and `task install:update`")
      end
      identities = [
        [paths[0], "compiler_sha256"], [paths[1], "gvm_wasm_sha256"],
        [paths[2], "gvm_js_sha256"], [paths[1].sub(/\.wasm\z/, ".capacity.json"), "gvm_capacity_sha256"]
      ]
      identities.each do |path, key|
        expected = record_value(key)
        raise setup_error("installation record is missing #{key}; rerun `task install:update`") unless expected
        unless expected.bytesize == 64 && /\A[0-9a-f]+\z/.match?(expected)
          raise setup_error("installation record has invalid #{key}; rerun `task install:update`")
        end
        raise setup_error("#{key.sub('_sha256', '')} does not match installed runtime identity; update artifacts and run `task install:update`") unless Digest::SHA256.file(path).hexdigest == expected
      end
    end

    sig { params(loader_source: String, schema_version: Integer).returns(T::Boolean) }
    def self.loader_supports_schema?(loader_source, schema_version)
      expected = schema_version.to_s
      found = T.let(false, T::Boolean)
      loader_source.scan(/MANIFEST_SCHEMA_VERSION\s*=\s*([0-9]+)/) do |captures|
        found = true if T.cast(captures, T::Array[String]).first == expected
      end
      found
    end

    sig { params(message: String).returns(String) }
    def setup_error(message) = "Mochi setup: #{message}"

    sig { params(explicit_root: T.nilable(String)).returns(String) }
    def resolve_development_root(explicit_root)
      return File.expand_path(explicit_root) if explicit_root

      dir_candidate = __dir__ ? File.expand_path("../../..", __dir__) : nil
      return dir_candidate if dir_candidate && checkout_directory?(dir_candidate)

      if @record && (recorded = record_value("checkout_root"))
        expanded = expand_record_path(recorded)
        return expanded if File.directory?(expanded)
      end

      unless $PROGRAM_NAME.empty? || $PROGRAM_NAME == "-e"
        found = find_checkout_ancestor(File.dirname(File.expand_path($PROGRAM_NAME)))
        return found if found
      end

      found = find_checkout_ancestor(Dir.pwd)
      return found if found

      dir_candidate || File.expand_path(".")
    end

    sig { params(start_dir: String).returns(T.nilable(String)) }
    def find_checkout_ancestor(start_dir)
      cursor = File.expand_path(start_dir)
      loop do
        return cursor if checkout_directory?(cursor)

        parent = File.dirname(cursor)
        return nil if parent == cursor

        cursor = parent
      end
    end

    sig { params(dir: String).returns(T::Boolean) }
    def checkout_directory?(dir)
      File.file?(File.join(dir, "runtime", "mochi-loader.js")) &&
        File.directory?(File.join(dir, "compiler-rb"))
    end
  end
end
