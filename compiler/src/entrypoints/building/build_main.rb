# typed: strict

require "fileutils"
require "sorbet-runtime"
require_relative "builder_man"
require_relative "transpiler"
require_relative "../../gvm/capacity_config"
require_relative "../../gvm/mrbc_compiler"
require_relative "../../sorbet/project_typechecker"
require_relative "../../batteries/core_battery"
require_relative "trace_helper"

module Mochi
  class BuildMain
    extend T::Sig
    include TraceHelper
    STATIC_ASSET_EXTS = T.let(%w[.css .svg .png .jpg .jpeg .gif .ico .woff .woff2].freeze, T::Array[String])

    sig { params(input_dir: String, output_dir: String, with_tc: T::Boolean,
      keep_granular_build_artifacts: T::Boolean, coverage: T::Boolean,
      capacity_config_path: T.nilable(String), inspector: T::Boolean).void }
    def build(input_dir, output_dir, with_tc = false, keep_granular_build_artifacts = false,
      coverage: false, capacity_config_path: nil, inspector: false)
      start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond).to_i
      trace = T.let(ENV["MOCHI_BUILD_TRACE"] == "1" ? BuildTrace.new("mochi_build.pftrace") : nil, T.nilable(BuildTrace))
      builder = T.let(nil, T.nilable(BuilderMan))
      succeeded = T.let(false, T::Boolean)
      if trace
        trace.write_clock_snapshot(start_time)
        trace.write_process_descriptor(pid: Process.pid, name: "MochiBuild", uuid: 100)
        trace.write_thread_descriptor(pid: Process.pid, tid: Process.pid, name: "MainThread", uuid: 101, parent_uuid: 100)
      end
      begin
        raise "Input & output directory need to be specified" if input_dir.empty? || output_dir.empty?
        validate_build_paths(input_dir, output_dir)
        puts "1. input_dir:#{input_dir}, output_dir:#{output_dir}"
        CapacityConfig.read(capacity_config_path) if capacity_config_path
        mrbc = MrbcCompiler.new(capacity_config_path: capacity_config_path)
        mrbc.validate_build_resources!
        InstallationPaths.new.validate_inspector_host! if inspector

        builder = BuilderMan.new(input_dir, output_dir)
        prepare_output_dir(output_dir)
        puts "BuildID: #{builder.build_id}"
        puts "Working Dir: #{Dir.pwd}"
        trace_slice(trace, "Setup", 1, "build") do
          builder.copy_ruby_code_to_pre_tp
          register_builtin_sources(builder)
          if with_tc
            builder.copy_ruby_code_base
            CoreBattery.generate(builder.ruby_src_dir)
          end
        end
        if with_tc
          raise "Sorbet typecheck failed" unless ProjectTypechecker.new(builder.ruby_src_dir).typecheck
        end
        transpiler = Compiler.new(verbose: ENV["MOCHI_VERBOSE_BUILD"] == "1",
          capacity_config_path: capacity_config_path, coverage: coverage, inspector: inspector)
        active_builder = builder
        trace_slice(trace, "Transpiling", 1, "build") do
          transpiler.transpile_directory(File.join(active_builder.pre_tp_dir, "lib"), output_dir, active_builder,
            project_dir: active_builder.pre_tp_dir, asset_root: active_builder.input_dir, trace: trace)
        end
        copy_entry_page(active_builder.input_dir, output_dir)
        copy_static_assets(active_builder.input_dir, output_dir)
        total_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond).to_i - start_time) / 1_000_000
        puts "> Total build took #{total_ms}ms"
        succeeded = true
      ensure
        trace&.close
        puts("Trace saved to mochi_build.pftrace") if succeeded && trace
        builder&.cleanup unless keep_granular_build_artifacts
      end
      nil
    end

    sig { params(builder: BuilderMan).void }
    def prepare_typecheck_tree(builder)
      builder.copy_ruby_code_to_pre_tp
      register_builtin_sources(builder)
      builder.copy_ruby_code_base
      CoreBattery.generate(builder.ruby_src_dir)
    end

    private

    sig { params(builder: BuilderMan).void }
    def register_builtin_sources(builder)
      authored_source = builder.all_staged_ruby_source
      sources = {
        "mochi_builtin_collections.rb" => Generated::MochiCollectionsRbFragment.get_ruby_code,
        "mochi_builtin_pointer.rb" => Generated::MochiPointerRbFragment.get_ruby_code,
        "mochi_builtin_layout.rb" => Generated::MochiLayoutRbFragment.get_ruby_code,
        "mochi_builtin_shortcuts.rb" => Generated::MochiShortcutsRbFragment.get_ruby_code,
        "mochi_builtin_drag.rb" => Generated::MochiDragRbFragment.get_ruby_code,
        "mochi_builtin_files.rb" => Generated::MochiFilesRbFragment.get_ruby_code,
        "mochi_builtin_json.rb" => Generated::JSONRbFragment.get_ruby_code,
        "mochi_builtin_time.rb" => Generated::TimeRbFragment.get_ruby_code,
        "mochi_builtin_download.rb" => Generated::MochiDownloadRbFragment.get_ruby_code
      }
      if authored_source.include?("MochiStore")
        sources["mochi_builtin_store.rb"] = Generated::MochiStoreRbFragment.get_ruby_code
      end
      if authored_source.include?("MochiMoney")
        sources["mochi_builtin_money.rb"] = Generated::MochiMoneyRbFragment.get_ruby_code
      end
      if authored_source.include?("MochiFormat")
        sources["mochi_builtin_format.rb"] = Generated::MochiFormatRbFragment.get_ruby_code
      end
      if authored_source.include?("AppRouter")
        sources["mochi_builtin_app_router.rb"] = Generated::AppRouterRbFragment.get_ruby_code
      end
      if authored_source.match?(/MochiIcons\.icon|FeatherIcon|feather-icon/)
        sources["mochi_builtin_icon.rb"] = Generated::IconBIRbFragment.get_ruby_code
      end
      if authored_source.match?(/FeatherIcon|feather-icon/)
        sources["mochi_builtin_feathericon_comp.rb"] = Generated::FeatherIconBIRbFragment.get_ruby_code
      end
      if authored_source.match?(/mochi-router|mochi-route|MochiRouter/)
        sources["mochi_router.rb"] = Generated::MochiRouterBIRbFragment.get_ruby_code
        sources["mochi_builtin_route_comp.rb"] = Generated::RouteBIRbFragment.get_ruby_code
      end
      sources.each do |filename, source|
        builder.register_generated_ruby_source(File.join(builder.pre_tp_dir, "lib", filename), source)
      end
    end

    sig { params(input_dir: String, output_dir: String).void }
    def validate_build_paths(input_dir, output_dir)
      input_path = File.expand_path(input_dir)
      raise "Input directory cannot be a symlink: #{input_dir}" if File.symlink?(input_path)
      raise "Input directory does not exist: #{input_dir}" unless Dir.exist?(input_path)
      input_path = File.realpath(input_path)
      output_expanded = File.expand_path(output_dir)
      raise "Build output cannot be a symlink: #{output_dir}" if File.symlink?(output_expanded)
      output_path = BuildPath.canonical(output_expanded)
      raise "Input and output directories must be different" if output_path == input_path
      raise "Build output cannot contain the input directory: #{output_dir}" if BuildPath.within?(input_path, output_path)
      if %w[lib public icons].any? { |name| BuildPath.within?(output_path, File.join(input_path, name)) }
        raise "Build output cannot be placed inside the input lib/, public/, or icons/ tree: #{output_dir}"
      end
      BuildPath.validate_input_tree(input_path, output_path)
    end

    sig { params(output_dir: String).void }
    def prepare_output_dir(output_dir)
      FileUtils.mkdir_p(output_dir)
      FileUtils.rm_rf(File.join(output_dir, "components"))
      ["bundle.js", "mochi-manifest.json"].each do |name|
        path = File.join(output_dir, name)
        File.delete(path) if File.file?(path)
      end
    end

    sig { params(input_dir: String, output_dir: String).void }
    def copy_entry_page(input_dir, output_dir)
      return if File.expand_path(input_dir) == File.expand_path(output_dir)
      source = File.join(input_dir, "index.html")
      FileUtils.cp(source, File.join(output_dir, "index.html")) if File.file?(source)
    end

    sig { params(input_dir: String, output_dir: String).void }
    def copy_static_assets(input_dir, output_dir)
      return if File.expand_path(input_dir) == File.expand_path(output_dir)
      public_source = File.join(input_dir, "public")
      if File.directory?(public_source)
        destination = File.join(output_dir, "public")
        FileUtils.rm_rf(destination) if File.exist?(destination)
        FileUtils.cp_r(public_source, destination)
      end
      Dir.children(input_dir).each do |entry|
        source = File.join(input_dir, entry)
        next unless File.file?(source) && STATIC_ASSET_EXTS.include?(File.extname(entry).downcase)
        FileUtils.cp(source, File.join(output_dir, entry))
      end
    end
  end
end
