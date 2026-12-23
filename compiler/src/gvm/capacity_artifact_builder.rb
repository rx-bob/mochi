# typed: strict

require "digest"
require "fileutils"
require "json"
require "open3"
require "securerandom"
require "sorbet-runtime"
require_relative "capacity_config"

module Mochi
  # Builds custom GVM profiles from an isolated copy of the runtime source.
  # The shared GVM checkout is never modified.
  class CapacityArtifactBuilder
    extend T::Sig

    Artifacts = T.type_alias { [String, String, String] }

    if RUBY_ENGINE == "spinel"
      module StatBridge
        ffi_func :mochi_file_stat_sig, [:str], :str
      end
    end

    sig { params(gvm_root: String, config: CapacityConfig, cache_root: T.nilable(String)).void }
    def initialize(gvm_root, config, cache_root: nil)
      @gvm_root = T.let(File.expand_path(gvm_root), String)
      @config = T.let(config, CapacityConfig)
      @cache_root = T.let(cache_root || File.join(Dir.home, ".cache", "mochi", "gvm-capacities"), String)
    end

    sig { returns(Artifacts) }
    def build
      identity = source_fingerprint
      cache_dir = File.join(@cache_root, "#{identity}-#{@config.fingerprint}")
      artifacts = artifact_paths(cache_dir)
      return artifacts if artifacts_complete?(artifacts)

      FileUtils.mkdir_p(@cache_root)
      lock = File.join(@cache_root, ".build.lock")
      acquire_lock(lock)
      begin
        return artifacts if artifacts_complete?(artifacts)
        work = File.join(@cache_root, ".build-#{Process.pid}-#{SecureRandom.hex(8)}")
        begin
          FileUtils.mkdir_p(work)
          FileUtils.cp_r(File.join(@gvm_root, "src"), work)
          FileUtils.cp_r(File.join(@gvm_root, "scripts"), work)
          write_profile(work)
          stdout, stderr, status = Open3.capture3("goose", "run", "scripts/build_wasm.goose", chdir: work)
          unless status.success?
            detail = [stderr.strip, stdout.strip].reject(&:empty?).join("\n")
            raise "Mochi capacity build failed with exit status #{status.exitstatus}: #{detail}"
          end
          built = artifact_paths(work)
          unless artifacts_complete?(built)
            raise "Mochi capacity build completed without runtime artifacts"
          end
          FileUtils.mkdir_p(cache_dir)
          FileUtils.mv(File.join(work, "dist"), File.join(cache_dir, "dist"))
        ensure
          FileUtils.rm_rf(work) if File.exist?(work)
        end
      ensure
        FileUtils.rm_rf(lock) if File.directory?(lock)
      end
      artifacts
    end

    private

    sig { params(root: String).returns(Artifacts) }
    def artifact_paths(root)
      dist = File.join(root, "dist")
      [File.join(dist, "mochi-gvm.wasm"), File.join(dist, "mochi-gvm.js"), File.join(dist, "mochi-gvm.capacity.json")]
    end

    sig { params(paths: Artifacts).returns(T::Boolean) }
    def artifacts_complete?(paths) = paths.all? { |path| File.file?(path) }

    sig { params(path: String).void }
    def acquire_lock(path)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 300
      loop do
        begin
          Dir.mkdir(path)
          return
        rescue Errno::EEXIST
          raise "timed out waiting for capacity artifact build lock #{path}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.1
        end
      end
    end

    sig { returns(String) }
    def source_fingerprint
      digest = Digest::SHA256.new
      files = %w[goose c h].flat_map do |extension|
        Dir.glob(File.join(@gvm_root, "src", "**", "*.#{extension}"))
      end + Dir.glob(File.join(@gvm_root, "scripts", "*"))
      use_native_file = digest.respond_to?(:update_file)
      files.select { |path| File.file?(path) }.sort.each do |path|
        digest << path.delete_prefix("#{@gvm_root}/") << "\0"
        if use_native_file
          T.unsafe(digest).update_file(path)
        else
          digest << File.binread(path)
        end
        digest << "\0"
      end
      tool_versions = cached_tool_versions
      %w[goose emcc wasm-opt].each do |tool|
        digest << tool << T.must(tool_versions[tool])
      end
      digest.hexdigest
    ensure
      T.unsafe(digest).close if digest&.respond_to?(:close)
    end

    sig { returns(T::Hash[String, String]) }
    def cached_tool_versions
      cache_path = File.join(File.dirname(@cache_root), "tool-versions.json")
      cache = T.let({}, T::Hash[String, T.untyped])
      if File.file?(cache_path)
        parsed = JSON.parse(File.read(cache_path))
        cache = parsed if parsed.is_a?(Hash)
      end
      dirty = T.let(false, T::Boolean)
      result = T.let({}, T::Hash[String, String])
      path_dirs = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR)
      %w[goose emcc wasm-opt].each do |tool|
        exec_path = T.let(nil, T.nilable(String))
        path_dirs.each do |dir|
          next if dir.empty?
          candidate = File.join(dir, tool)
          if File.file?(candidate) && File.executable?(candidate)
            exec_path = candidate
            break
          end
        end
        raise "Mochi capacity build requires #{tool} on PATH" unless exec_path
        sig = tool_stat_sig(exec_path)
        cached = cache[tool]
        if !sig.empty? && cached.is_a?(Hash) && cached["sig"] == sig && cached["version"].is_a?(String)
          result[tool] = cached["version"]
        else
          stdout, _stderr, status = Open3.capture3(tool, "--version")
          raise "Mochi capacity build requires #{tool} --version to succeed" unless status.success?
          result[tool] = stdout
          if !sig.empty?
            cache[tool] = { "sig" => sig, "version" => stdout }
            dirty = true
          end
        end
      rescue Errno::ENOENT
        raise "Mochi capacity build requires #{tool} on PATH"
      end
      if dirty
        FileUtils.mkdir_p(File.dirname(cache_path))
        File.write(cache_path, JSON.generate(cache))
      end
      result
    rescue JSON::ParserError
      result = T.let({}, T::Hash[String, String])
      %w[goose emcc wasm-opt].each do |tool|
        stdout, _stderr, status = Open3.capture3(tool, "--version")
        raise "Mochi capacity build requires #{tool} --version to succeed" unless status.success?
        result[tool] = stdout
      rescue Errno::ENOENT
        raise "Mochi capacity build requires #{tool} on PATH"
      end
      result
    end

    sig { params(path: String).returns(String) }
    def tool_stat_sig(path)
      if defined?(StatBridge)
        T.unsafe(StatBridge).mochi_file_stat_sig(path)
      else
        resolved = File.realpath(path)
        st = File.stat(resolved)
        "#{resolved}|#{st.size}|#{st.mtime.to_i}|#{st.mtime.nsec}"
      end
    rescue SystemCallError
      ""
    end

    sig { params(work: String).void }
    def write_profile(work)
      names = {
        "scratch_bytes" => "SCRATCH_CAPACITY_BYTES", "scratch_objects" => "SCRATCH_CAPACITY_OBJECTS",
        "scratch_ivars" => "SCRATCH_CAPACITY_IVARS", "scratch_slots" => "SCRATCH_CAPACITY_SLOTS",
        "state_classes" => "MAX_STATE_CLASSES", "state_objects" => "MAX_STATE_OBJECTS",
        "state_ivars" => "MAX_STATE_IVARS", "state_slots" => "MAX_STATE_SLOTS",
        "state_bytes" => "MAX_STATE_BYTES", "state_components" => "MAX_STATE_COMPONENTS",
        "promotion_depth" => "MAX_PROMOTION_DEPTH", "bindings" => "MAX_BINDINGS",
        "abi_call_args" => "ABI_MAX_CALL_ARGS", "abi_bytecode_bytes" => "ABI_MAX_BYTECODE",
        "host_emit_envelope_bytes" => "HOST_OUTBOX_CAPACITY"
      }
      config_source = "// Generated for capacity profile #{@config.fingerprint}.\nnamespace vm;\n\n"
      names.each { |field, name| config_source << "let #{name} = #{@config[field]};\n" }
      config_source << "let METADATA_MAX_BYTES = #{@config.metadata_max_bytes};\n"
      File.write(File.join(work, "src", "gvm", "capacity_config.goose"), config_source)

      host = {
        "host_patch_bytes" => "MOCHI_PATCH_CAPACITY", "host_fetch_envelope_bytes" => "MOCHI_FETCH_CAPACITY",
        "host_emit_envelope_bytes" => "MOCHI_EMIT_CAPACITY", "host_event_args_bytes" => "MOCHI_EVENT_ARGS_CAPACITY",
        "host_command_bytes" => "MOCHI_HOST_CAPACITY"
      }
      header = +"#ifndef MOCHI_CAPACITY_PROFILE_H\n#define MOCHI_CAPACITY_PROFILE_H\n"
      header << "#define MOCHI_CAPACITY_FINGERPRINT \"#{@config.fingerprint}\"\n"
      header << "#define MOCHI_METADATA_MAX_BYTES #{@config.metadata_max_bytes}\n"
      host.each { |field, macro| header << "#define #{macro} #{@config[field]}\n" }
      header << "#define MOCHI_CAPACITY_PROFILE_JSON #{JSON.generate(@config.profile_json)}\n#endif\n"
      File.write(File.join(work, "src", "gvm", "include", "mochi_capacity_profile.h"), header)

      script = File.read(File.join(work, "scripts", "build_wasm.goose"))
      script = script.gsub("100663296", @config["memory_bytes"].to_s)
      script = script.gsub("64K", "#{@config["goose_stack_bytes"] / 1024}K")
      script = script.gsub("1048576", @config["wasm_stack_bytes"].to_s)
      File.write(File.join(work, "scripts", "build_wasm.goose"), script)
    end
  end
end
