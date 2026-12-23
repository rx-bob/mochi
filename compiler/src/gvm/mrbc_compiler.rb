# typed: strict

require "open3"
require "tempfile"
require "fileutils"
require "digest/sha1"
require "json"
require "sorbet-runtime"
require_relative "source_preparer"
require_relative "rite_verifier"
require_relative "rite_debug_info"
require_relative "package_graph"
require_relative "capacity_config"
require_relative "capacity_artifact_builder"
require_relative "../tooling/installation_paths"
require_relative "manifest_serializer"
require_relative "../webcomponents/component_prop_attributes"
require_relative "../sorbet/type_stripper"
require_relative "../html/goose_html"

module Mochi
  if RUBY_ENGINE == "spinel"
    module MrbcBridge
      ffi_func :mochi_mrbc_compile_to_chi, [:binstr, :size_t, :str, :str, :int], :int
      ffi_func :mochi_mrbc_last_error, [], :str
      ffi_func :mochi_mrbc_ensure_init, [], :int
      ffi_func :mochi_mrbc_batch_reset, [], :void
      ffi_func :mochi_mrbc_batch_add, [:binstr, :size_t, :str, :str, :int], :int
      ffi_func :mochi_mrbc_batch_run, [:int, :int], :int
      ffi_func :mochi_mrbc_batch_start, [:int, :int], :int
      ffi_func :mochi_mrbc_batch_wait, [], :int
      ffi_func :mochi_mrbc_batch_error_index, [], :int
      ffi_func :mochi_mrbc_batch_error_code, [], :int
      ffi_func :mochi_mrbc_batch_error_msg, [], :str
    end
  end

  class MrbcCompiler
    extend T::Sig
    RITE_HEADER = T.let("RITE0400\0\0".b.freeze, String)
    COMPONENTS_DIR = T.let("components", String)
    INSPECTOR_HOST = T.let("mochi-inspector.js", String)

    sig do
      params(mrbc_path: T.nilable(String), wasm_source: T.nilable(String),
        js_source: T.nilable(String), loader_source: T.nilable(String),
        format_host_source: T.nilable(String), inspector: T::Boolean,
        inspector_host_source: T.nilable(String), capacity_config_path: T.nilable(String),
        coverage: T::Boolean,
        capacity_artifacts: T.nilable(CapacityArtifactBuilder::Artifacts),
        capacity_config: T.nilable(CapacityConfig)).void
    end
    def initialize(mrbc_path: ENV["MRBC"], wasm_source: ENV["MOCHI_GVM_WASM"],
      js_source: ENV["MOCHI_GVM_JS"], loader_source: ENV["MOCHI_LOADER"],
      format_host_source: ENV["MOCHI_FORMAT_HOST"], inspector: false,
      inspector_host_source: ENV["MOCHI_INSPECTOR_HOST"], capacity_config_path: nil, coverage: false,
      capacity_artifacts: nil, capacity_config: nil)
      @mrbc_path = T.let(mrbc_path, T.nilable(String))
      @wasm_source = T.let(wasm_source, T.nilable(String))
      @js_source = T.let(js_source, T.nilable(String))
      @loader_source = T.let(loader_source, T.nilable(String))
      @format_host_source = T.let(format_host_source, T.nilable(String))
      @inspector = T.let(inspector, T::Boolean)
      @inspector_host_source = T.let(inspector_host_source, T.nilable(String))
      @coverage = T.let(coverage, T::Boolean)
      @capacity_config = T.let(capacity_config || (capacity_config_path ? CapacityConfig.read(capacity_config_path) : CapacityConfig.default), CapacityConfig)
      @capacity_artifacts = T.let(capacity_artifacts, T.nilable(CapacityArtifactBuilder::Artifacts))
      @prevalidated_capacity_artifacts = T.let(capacity_artifacts, T.nilable(CapacityArtifactBuilder::Artifacts))
      @runtime_assets_validated = T.let(false, T::Boolean)
      @manifest_path = T.let(nil, T.nilable(String))
      @chi_paths = T.let([], T::Array[String])
      @helper_chi_paths = T.let([], T::Array[String])
      @ruby_package_paths = T.let([], T::Array[String])
      @prelude_path = T.let(nil, T.nilable(String))
      @wasm_path = T.let(nil, T.nilable(String))
      @js_path = T.let(nil, T.nilable(String))
      @loader_path = T.let(nil, T.nilable(String))
      @format_host_path = T.let(nil, T.nilable(String))
      @inspector_host_path = T.let(nil, T.nilable(String))
      @host_adapter_paths = T.let({}, T::Hash[String, String])
      @package_graph = T.let(nil, T.nilable(Packaging::PackageGraph))
      @warnings = T.let([], T::Array[String])
      @advisory_warnings = T.let([], T::Array[String])
    end

    sig { returns(T.nilable(String)) }; attr_reader :manifest_path
    sig { returns(T::Array[String]) }; attr_reader :chi_paths
    sig { returns(T::Array[String]) }; attr_reader :helper_chi_paths
    sig { returns(T::Array[String]) }; attr_reader :ruby_package_paths
    sig { returns(T.nilable(String)) }; attr_reader :prelude_path
    sig { returns(T.nilable(String)) }; attr_reader :wasm_path
    sig { returns(T.nilable(String)) }; attr_reader :js_path
    sig { returns(T.nilable(String)) }; attr_reader :loader_path
    sig { returns(T.nilable(String)) }; attr_reader :format_host_path
    sig { returns(T.nilable(String)) }; attr_reader :inspector_host_path
    sig { returns(T::Hash[String, String]) }; attr_reader :host_adapter_paths
    sig { returns(T.nilable(Packaging::PackageGraph)) }; attr_reader :package_graph
    sig { returns(T.nilable(CapacityArtifactBuilder::Artifacts)) }; attr_reader :capacity_artifacts
    sig { returns(CapacityConfig) }; attr_reader :capacity_config
    sig { returns(T::Array[String]) }; attr_reader :warnings
    sig { returns(T::Array[String]) }; attr_reader :advisory_warnings

    sig { params(components: T::Array[MochiComponent], output_dir: String,
      prelude_sources: T::Array[PreludeSource], helpers: T::Array[HelperUnit],
      resources: T::Array[PackageResource], format_host: T::Boolean,
      search_roots: T::Array[String], project_root: T.nilable(String), legacy_prelude: T::Boolean,
      coverage: T::Boolean).void }
    def compile_graph(components, output_dir, prelude_sources, helpers = [], resources = [],
      format_host = false, search_roots = [], project_root = nil, legacy_prelude: false, coverage: @coverage)
      reset_build_state
      inspector_source = @inspector ? resolve_inspector_source : nil
      validate_component_inventory!(components)
      FileUtils.mkdir_p(output_dir)
      components_dir = File.join(output_dir, COMPONENTS_DIR)
      FileUtils.mkdir_p(components_dir)
      Dir.glob(File.join(components_dir, "*.json")).each { |path| File.delete(path) }
      resolve_mrbc

      graph = Packaging::PackageGraph.build(components, prelude_sources, helpers, search_roots, project_root)
      @package_graph = graph
      @prelude_path = compile_source(T.must(prelude_sources.first).source, File.join(components_dir, "prelude.chi"), label: "prelude") if legacy_prelude && !prelude_sources.empty?
      if format_host
        graph.ensure_capability("formatting")
        components.each do |component|
          component.manifest.formatting = true
          component.manifest.capabilities << "formatting" unless component.manifest.capabilities.include?("formatting")
        end
      end

      sorted_components = graph.component_order
      ComponentPropAttributes.apply(sorted_components.map(&:manifest))
      package_paths = {}
      if RUBY_ENGINE == "spinel" && @mrbc_path.nil?
        batch_meta = T.let([], T::Array[[String, String, String, T.nilable(String), Integer]])
        MrbcBridge.mochi_mrbc_batch_reset
        graph.ruby_order.each do |package|
          destination = File.join(components_dir, package.file)
          package_paths[package.id] = destination
          src_name = package.source_path || package.id
          prepared = SorbetTypeStripper.strip(package.source)
          prepared = ComputedSource.prepare(prepared, src_name, package.line_offset)
          MrbcBridge.mochi_mrbc_batch_add(prepared, prepared.bytesize, src_name, destination, 1)
          batch_meta << [package.source, destination, package.id, package.source_path, package.line_offset]
        end
        sorted_components.each do |component|
          manifest = component.manifest
          destination = File.join(components_dir, manifest.chi_file)
          src_name = manifest.source_file || manifest.tag_name
          prepared = SorbetTypeStripper.strip(component.ruby_code)
          prepared = ComputedSource.prepare(prepared, src_name, component.source_line_offset)
          MrbcBridge.mochi_mrbc_batch_add(prepared, prepared.bytesize, src_name, destination, 1)
          batch_meta << [component.ruby_code, destination, manifest.tag_name, manifest.source_file, component.source_line_offset]
        end
        # Kick off 4 forked mrbc+prism workers in the background while the parent
        # serializes descriptors, clones runtime assets, emits styles, and writes the entry manifest.
        MrbcBridge.mochi_mrbc_batch_start(4, 1)
        @ruby_package_paths = graph.ruby_order.map { |package| package_paths.fetch(package.id) }
        @helper_chi_paths = graph.ruby_order.filter_map { |package| package_paths[package.id] if package.helper }
        @chi_paths = sorted_components.map { |component| File.join(components_dir, component.manifest.chi_file) }

        FileOpsBridge.mochi_write_files_batch_reset
        sorted_components.each do |component|
          desc_path = File.join(output_dir, COMPONENTS_DIR, "#{component.manifest.tag_name}.json")
          desc_json = ManifestSerializer.component_descriptor(component.manifest, coverage: coverage)
          FileOpsBridge.mochi_write_files_batch_add(desc_path, desc_json, desc_json.bytesize)
        end
        copy_runtime_assets(output_dir, graph, format_host, inspector_source)
        package_resources = collect_resources(components, resources)
        emit_resource_files(package_resources, output_dir)
        @manifest_path = File.join(output_dir, "mochi-manifest.json")
        File.write(@manifest_path, ManifestSerializer.entry_manifest(
          components: sorted_components, graph: graph, resources: package_resources,
          capacity_profile: @capacity_config.profile_json, capacity_values: @capacity_config.values,
          prelude_file: @prelude_path && File.basename(@prelude_path),
          format_host: @format_host_path && File.basename(@format_host_path),
          inspector_host: @inspector_host_path && File.basename(@inspector_host_path),
          wasm_file: @wasm_path && File.basename(@wasm_path), js_file: @js_path && File.basename(@js_path),
          loader_file: @loader_path && File.basename(@loader_path)))

        brc = MrbcBridge.mochi_mrbc_batch_wait
        if brc != 0
          err_idx = MrbcBridge.mochi_mrbc_batch_error_index
          MrbcBridge.mochi_mrbc_batch_reset
          FileOpsBridge.mochi_write_files_batch_reset
          if err_idx >= 0 && err_idx < batch_meta.length
            meta = T.must(batch_meta[err_idx])
            compile_source(meta[0], meta[1], label: meta[2], source_path: meta[3], source_line_offset: meta[4])
          end
          raise "mrbc batch compile failed (#{brc}): #{MrbcBridge.mochi_mrbc_batch_error_msg}"
        end
        MrbcBridge.mochi_mrbc_batch_reset

        # Use 4 threads (measured 1.75x faster than 8 on macOS APFS directory locks).
        wrc = FileOpsBridge.mochi_write_files_batch_run(4)
        FileOpsBridge.mochi_write_files_batch_reset
        raise "Failed to write component descriptors" if wrc != 0
        return
      else
        graph.ruby_order.each do |package|
          destination = File.join(components_dir, package.file)
          compile_source(package.source, destination, label: package.id, source_path: package.source_path, source_line_offset: package.line_offset)
          package_paths[package.id] = destination
        end
        sorted_components.each do |component|
          manifest = component.manifest
          compile_source(component.ruby_code, File.join(components_dir, manifest.chi_file), label: manifest.tag_name,
            source_path: manifest.source_file, source_line_offset: component.source_line_offset)
        end
      end
      @ruby_package_paths = graph.ruby_order.map { |package| package_paths.fetch(package.id) }
      @helper_chi_paths = graph.ruby_order.filter_map { |package| package_paths[package.id] if package.helper }
      @chi_paths = sorted_components.map { |component| File.join(components_dir, component.manifest.chi_file) }

      sorted_components.each do |component|
        desc_path = File.join(output_dir, COMPONENTS_DIR, "#{component.manifest.tag_name}.json")
        File.write(desc_path, ManifestSerializer.component_descriptor(component.manifest, coverage: coverage))
      end
      copy_runtime_assets(output_dir, graph, format_host, inspector_source)
      package_resources = collect_resources(components, resources)
      emit_resource_files(package_resources, output_dir)
      @manifest_path = File.join(output_dir, "mochi-manifest.json")
      File.write(@manifest_path, ManifestSerializer.entry_manifest(
        components: sorted_components, graph: graph, resources: package_resources,
        capacity_profile: @capacity_config.profile_json, capacity_values: @capacity_config.values,
        prelude_file: @prelude_path && File.basename(@prelude_path),
        format_host: @format_host_path && File.basename(@format_host_path),
        inspector_host: @inspector_host_path && File.basename(@inspector_host_path),
        wasm_file: @wasm_path && File.basename(@wasm_path), js_file: @js_path && File.basename(@js_path),
        loader_file: @loader_path && File.basename(@loader_path)))
    end

    sig { params(components: T::Array[MochiComponent], output_dir: String,
      prelude_code: String, helpers: T::Array[HelperUnit], resources: T::Array[PackageResource],
      format_host: T::Boolean).void }
    def compile(components, output_dir, prelude_code = "", helpers = [], resources = [], format_host = false)
      prelude_sources = prelude_code.strip.empty? ? [] : [PreludeSource.new(absolute_path: "", source_path: "prelude.rb", source: prelude_code)]
      compile_graph(components, output_dir, prelude_sources, helpers, resources, format_host, [], nil,
        legacy_prelude: !prelude_sources.empty?)
    end

    sig { void }
    def validate_emitted_resources!
      return if @warnings.empty?
      details = @warnings.map { |warning| "- #{warning}" }.join("\n")
      raise "Mochi setup: build resources are incomplete:\n#{details}"
    end

    sig { void }
    def validate_build_resources!
      resolve_mrbc
      if @capacity_config.fingerprint == CapacityConfig.default.fingerprint
        InstallationPaths.new.validate_build_resources!
      end
      wasm = selected_wasm_source || raise("Mochi setup: required resource 'gvm_wasm' not found; set MOCHI_GVM_WASM or run `task install`")
      js = selected_js_source || raise("Mochi setup: required runtime JS not found; set MOCHI_GVM_JS or run `task install`")
      loader = resolve_loader_source || raise("Mochi setup: required resource 'loader' not found; set MOCHI_LOADER or run `task install`")
      validate_runtime_assets!(wasm, js, loader)
      @runtime_assets_validated = true
    end

    sig { params(source: String, output_path: String, label: String, source_path: T.nilable(String), source_line_offset: Integer).returns(String) }
    def compile_source(source, output_path, label:, source_path: nil, source_line_offset: 1)
      prepared = SorbetTypeStripper.strip(source)
      prepared = GvmSourcePreparer.prepare_and_validate(prepared, source_path || label, source_line_offset)
      out_dir = File.dirname(output_path)
      FileUtils.mkdir_p(out_dir) unless Dir.exist?(out_dir)

      if RUBY_ENGINE == "spinel" && @mrbc_path.nil?
        rc = MrbcBridge.mochi_mrbc_compile_to_chi(prepared, prepared.bytesize, source_path || label, output_path, 1)
        return output_path if rc == 0
        raw_err = MrbcBridge.mochi_mrbc_last_error
        if rc == -2
          _kind, irep_s, pc_s, construct = raw_err.split("\t", 4)
          irep_index = irep_s.to_i
          pc = pc_s.to_i
          Tempfile.create(["mochi-#{safe_name(label)}-", ".rb"]) do |ruby_file|
            Tempfile.create(["mochi-#{safe_name(label)}-", ".mrb"]) do |bytecode_file|
              ruby_file.write(prepared)
              ruby_file.flush
              run_mrbc(ruby_file.path, bytecode_file.path, source_path, source_line_offset, debug: true)
              debug_line = RiteDebugInfo.line_for(File.binread(bytecode_file.path), irep_index, pc)
              if debug_line
                authored_line = debug_line + source_line_offset - 1
                if source_path && File.file?(source_path) && authored_line > File.readlines(source_path).length
                  raise "#{source_path}: unsupported #{construct}; no exact authored source span available (generated code, IREP ##{irep_index} at pc=#{pc})"
                end
                raise "#{source_path || label}:#{authored_line}: unsupported #{construct} (IREP ##{irep_index} at pc=#{pc})"
              end
              raise "#{source_path || label}: unsupported #{construct}; no exact authored source span available (IREP ##{irep_index} at pc=#{pc})"
            end
          end
        elsif rc == -3
          _kind, _irep_s, _pc_s, msg = raw_err.split("\t", 4)
          raise "#{msg} in #{source_path ? "#{label} (#{source_path})" : label}"
        else
          message = raw_err
          message = adjust_source_line_numbers(message, source_path, source_line_offset) if source_path
          raise "mrbc exited with 1: #{message.strip}"
        end
      end

      Tempfile.create(["mochi-#{safe_name(label)}-", ".rb"]) do |ruby_file|
        Tempfile.create(["mochi-#{safe_name(label)}-", ".mrb"]) do |bytecode_file|
          ruby_file.write(prepared)
          ruby_file.flush
          run_mrbc(ruby_file.path, bytecode_file.path, source_path, source_line_offset)
          bytes = File.binread(bytecode_file.path)
          begin
            RiteVerifier.verify!(bytes, source_path ? "#{label} (#{source_path})" : label)
          rescue RiteVerifier::Unsupported => error
            run_mrbc(ruby_file.path, bytecode_file.path, source_path, source_line_offset, debug: true)
            debug_line = RiteDebugInfo.line_for(File.binread(bytecode_file.path), error.irep_index, error.pc)
            if debug_line
              authored_line = debug_line + source_line_offset - 1
              if source_path && File.file?(source_path) && authored_line > File.readlines(source_path).length
                raise "#{source_path}: unsupported #{error.construct}; no exact authored source span available (generated code, IREP ##{error.irep_index} at pc=#{error.pc})"
              end
              raise "#{source_path || label}:#{authored_line}: unsupported #{error.construct} (IREP ##{error.irep_index} at pc=#{error.pc})"
            end
            raise "#{source_path || label}: unsupported #{error.construct}; no exact authored source span available (IREP ##{error.irep_index} at pc=#{error.pc})"
          end
          unless bytes.bytesize > RITE_HEADER.bytesize && bytes.start_with?(RITE_HEADER)
            raise "invalid RITE header for #{label}"
          end
          File.binwrite(output_path, bytes.byteslice(RITE_HEADER.bytesize, bytes.bytesize - RITE_HEADER.bytesize).to_s)
        end
      end
      output_path
    end

    sig { returns(String) }
    def resolve_mrbc
      @mrbc_path || InstallationPaths.new.mrbc || raise("Mochi setup: mrbc not found; set MRBC or run `task install`")
    end

    sig { returns(T.nilable(String)) }
    def self.find_mrbc
      InstallationPaths.new.mrbc
    end

    sig { params(components: T::Array[MochiComponent], extra: T::Array[PackageResource]).returns(T::Array[PackageResource]) }
    def collect_resources(components, extra)
      resources = {}
      (components.flat_map { |component| component.manifest.style_resources } + extra).each do |resource|
        previous = resources[resource.id]
        if previous
          if previous.kind != resource.kind || previous.text != resource.text || previous.output_file != resource.output_file
            raise "conflicting package resource '#{resource.id}'"
          end
          next
        end
        resources[resource.id] = resource
      end
      resources.values.sort_by(&:id).map do |resource|
        next resource unless resource.kind == "style" && resource.output_file.nil?
        PackageResource.new(id: resource.id, kind: resource.kind, text: resource.text,
          output_file: File.join(COMPONENTS_DIR, "styles", "#{Digest::SHA1.hexdigest(resource.id)[0, 12]}.css"),
          source_path: resource.source_path)
      end
    end

    sig { params(resources: T::Array[PackageResource], output_dir: String).void }
    def emit_resource_files(resources, output_dir)
      ["mochi-icons", File.join(COMPONENTS_DIR, "styles")].each do |relative|
        path = File.join(output_dir, relative)
        FileUtils.rm_rf(path) if File.directory?(path)
      end
      resources.each do |resource|
        next unless (relative = resource.output_file)
        destination = File.join(output_dir, relative)
        FileUtils.mkdir_p(File.dirname(destination))
        source = resource.source_path
        if source && File.file?(source)
          if RUBY_ENGINE == "spinel"
            rc = FileOpsBridge.mochi_clone_file(source, destination)
            FileUtils.cp(source, destination) if rc != 0
          else
            FileUtils.cp(source, destination)
          end
        elsif resource.text
          File.write(destination, resource.text)
        else
          raise "package resource '#{resource.id}' has no source file or text"
        end
      end
    end

    sig { params(output_dir: String, graph: Packaging::PackageGraph, format_host: T::Boolean, inspector_source: T.nilable(String), skip_validation: T::Boolean, skip_core_copies: T::Boolean).void }
    def copy_runtime_assets(output_dir, graph, format_host, inspector_source, skip_validation: false, skip_core_copies: false)
      wasm_source = selected_wasm_source
      js_source = selected_js_source
      loader_source = resolve_loader_source
      validate_runtime_assets!(wasm_source, js_source, loader_source) unless skip_validation
      if skip_core_copies
        @wasm_path = wasm_source && File.join(output_dir, "mochi-gvm.wasm")
        @js_path = js_source && File.join(output_dir, "mochi-gvm.js")
        @loader_path = loader_source && File.join(output_dir, "mochi-loader.js")
      else
        @wasm_path = copy_asset(wasm_source, output_dir, "mochi-gvm.wasm")
        @js_path = copy_asset(js_source, output_dir, "mochi-gvm.js")
        @loader_path = copy_asset(loader_source, output_dir, "mochi-loader.js")
      end
      used_hosts = graph.capabilities.values.filter_map(&:host)
      used_hosts << "mochi-format.js" if format_host
      used_hosts.uniq.sort.each do |host|
        source = host == "mochi-format.js" ? resolve_format_host_source : resolve_host_adapter_source(host)
        path = copy_asset(source, output_dir, host)
        if path
          @host_adapter_paths[host] = path
        else
          environment_key = host_environment_key(host)
          @warnings << "#{host} not found; add it under runtime/ or set its source explicitly"
          @warnings[-1] = "#{host} not found; add it under runtime/ or set #{environment_key} explicitly"
        end
      end
      @format_host_path = @host_adapter_paths["mochi-format.js"]
      stale_hosts = %w[mochi-download.js mochi-time.js mochi-format.js mochi-fetch.js mochi-layout.js mochi-shortcuts.js mochi-pointer.js mochi-drag.js mochi-files.js]
      (stale_hosts - used_hosts).each do |host|
        stale = File.join(output_dir, host)
        File.delete(stale) if File.file?(stale)
      end
      if @inspector
        @inspector_host_path = copy_asset(inspector_source, output_dir, INSPECTOR_HOST)
        @advisory_warnings << "#{INSPECTOR_HOST} not found under runtime/; set MOCHI_INSPECTOR_HOST to an inspector runtime" unless @inspector_host_path
      else
        stale = File.join(output_dir, INSPECTOR_HOST)
        File.delete(stale) if File.file?(stale)
      end
      @warnings << "mochi-gvm.wasm not found; set MOCHI_GVM_WASM or place mochi-gvm/dist/mochi-gvm.wasm" unless @wasm_path
      @warnings << "mochi-gvm.js not found; set MOCHI_GVM_JS or place mochi-gvm/dist/mochi-gvm.js" unless @js_path
      @warnings << "mochi-loader.js not found; set MOCHI_LOADER or add runtime/mochi-loader.js" unless @loader_path
    end

    sig { params(output_dir: String).void }
    def copy_core_runtime_assets(output_dir)
      @wasm_path = copy_asset(selected_wasm_source, output_dir, "mochi-gvm.wasm")
      @js_path = copy_asset(selected_js_source, output_dir, "mochi-gvm.js")
      @loader_path = copy_asset(resolve_loader_source, output_dir, "mochi-loader.js")
    end

    sig { returns(T.nilable(String)) }
    def resolve_inspector_source
      if @inspector_host_source
        return validate_override(@inspector_host_source, "MOCHI_INSPECTOR_HOST")
      end
      InstallationPaths.new.host_adapter(INSPECTOR_HOST)
    end

    private

    sig { void }
    def reset_build_state
      @manifest_path = nil
      @chi_paths.clear
      @helper_chi_paths.clear
      @ruby_package_paths.clear
      @prelude_path = nil
      @wasm_path = nil
      @js_path = nil
      @loader_path = nil
      @format_host_path = nil
      @inspector_host_path = nil
      @host_adapter_paths.clear
      @package_graph = nil
      @warnings.clear
      @advisory_warnings.clear
      @capacity_artifacts = @prevalidated_capacity_artifacts
    end

    sig { params(components: T::Array[MochiComponent]).void }
    def validate_component_inventory!(components)
      tags = {}
      classes = {}
      components.each do |component|
        tag = component.manifest.tag_name
        if (previous = tags[tag])
          raise "duplicate component tag '#{tag}' at #{component_location(previous)} and #{component_location(component)}"
        end
        tags[tag] = component
        name = component.manifest.class_name
        if (previous = classes[name])
          raise "duplicate component class '#{name}' at #{component_location(previous)} and #{component_location(component)}"
        end
        classes[name] = component
      end
    end

    sig { params(component: MochiComponent).returns(String) }
    def component_location(component)
      component.class_line <= 0 ? component.absolute_path : "#{component.absolute_path}:#{component.class_line}"
    end

    sig { params(wasm_path: T.nilable(String), js_path: T.nilable(String), loader_path: T.nilable(String)).void }
    def validate_runtime_assets!(wasm_path, js_path, loader_path)
      if wasm_path
        if RUBY_ENGINE == "spinel"
          valid_magic = FileOpsBridge.mochi_check_wasm_magic(wasm_path)
          raise "Mochi setup: #{wasm_path} is not a WebAssembly runtime; rebuild Mochi GVM" unless valid_magic == 1
        else
          wasm = File.binread(wasm_path, 8)
          unless wasm.bytesize >= 8 && wasm.byteslice(0, 4) == "\0asm".b
            raise "Mochi setup: #{wasm_path} is not a WebAssembly runtime; rebuild Mochi GVM"
          end
        end
        profile_path = wasm_path.sub(/\.wasm\z/, ".capacity.json")
        raise "Mochi setup: capacity profile metadata is missing beside #{wasm_path}; rebuild GVM" unless File.file?(profile_path)
        actual = JSON.parse(File.read(profile_path))
        expected = JSON.parse(@capacity_config.profile_json)
        unless actual == expected
          fingerprint = actual.is_a?(Hash) ? actual.fetch("fingerprint", "invalid") : "invalid"
          raise "Mochi setup: GVM capacity profile mismatch (expected #{@capacity_config.fingerprint}, actual #{fingerprint}); select or rebuild the matching runtime"
        end
      end
      if js_path
        runtime_js = File.read(js_path)
        raise "Mochi setup: #{js_path} is empty; rebuild Mochi GVM" if runtime_js.empty?
        raise "Mochi setup: #{js_path} is not Mochi's GVM JavaScript runtime; rebuild with `task gvm:wasm`" unless runtime_js.include?("MochiModule")
      end
      if loader_path && !InstallationPaths.loader_supports_schema?(File.read(loader_path), Packaging::SCHEMA_VERSION)
        raise "Mochi setup: #{loader_path} does not support bundle schema #{Packaging::SCHEMA_VERSION}; update Mochi runtime resources"
      end
    rescue JSON::ParserError => error
      raise "Mochi setup: invalid GVM capacity profile metadata at #{profile_path}: #{error.message}"
    end


    sig { params(source: T.nilable(String), output_dir: String, filename: String).returns(T.nilable(String)) }
    def copy_asset(source, output_dir, filename)
      return nil unless source && File.file?(source)
      destination = File.join(output_dir, filename)
      if RUBY_ENGINE == "spinel"
        rc = FileOpsBridge.mochi_clone_file(source, destination)
        FileUtils.cp(source, destination) if rc != 0
      else
        FileUtils.cp(source, destination)
      end
      destination
    end

    sig { returns(T.nilable(String)) }
    def resolve_wasm_source
      return validate_override(@wasm_source, "MOCHI_GVM_WASM") if @wasm_source
      InstallationPaths.new.wasm
    end

    sig { returns(T.nilable(String)) }
    def selected_wasm_source
      artifacts = custom_capacity_artifacts
      artifacts ? artifacts[0] : resolve_wasm_source
    end

    sig { returns(T.nilable(String)) }
    def selected_js_source
      artifacts = custom_capacity_artifacts
      artifacts ? artifacts[1] : resolve_js_source
    end

    sig { returns(T.nilable(CapacityArtifactBuilder::Artifacts)) }
    def custom_capacity_artifacts
      return nil if @capacity_config.fingerprint == CapacityConfig.default.fingerprint
      return @capacity_artifacts if @capacity_artifacts
      gvm_root = InstallationPaths.new.gvm_root
      raise "Mochi setup: GVM source not found for custom capacity build" unless gvm_root
      @capacity_artifacts = CapacityArtifactBuilder.new(gvm_root, @capacity_config).build
    end

    sig { returns(T.nilable(String)) }
    def resolve_js_source
      return validate_override(@js_source, "MOCHI_GVM_JS") if @js_source
      if @wasm_source
        sibling = @wasm_source.sub(/\.wasm\z/, ".js")
        raise "Mochi setup: MOCHI_GVM_WASM override has no sibling runtime JS at #{sibling}; set MOCHI_GVM_JS to the matching file" unless File.file?(sibling)
        return File.expand_path(sibling)
      end
      InstallationPaths.new.js
    end

    sig { returns(T.nilable(String)) }
    def resolve_loader_source
      @loader_source ? validate_override(@loader_source, "MOCHI_LOADER") : InstallationPaths.new.loader
    end

    sig { returns(T.nilable(String)) }
    def resolve_format_host_source
      @format_host_source ? validate_override(@format_host_source, "MOCHI_FORMAT_HOST") : InstallationPaths.new.host_adapter("mochi-format.js")
    end

    sig { params(host: String).returns(T.nilable(String)) }
    def resolve_host_adapter_source(host)
      key = host_environment_key(host)
      override = ENV[key]
      override ? validate_override(override, key) : InstallationPaths.new.host_adapter(host)
    end

    sig { params(host: String).returns(String) }
    def host_environment_key(host)
      return "MOCHI_FORMAT_HOST" if host == "mochi-format.js"
      return "MOCHI_INSPECTOR_HOST" if host == INSPECTOR_HOST
      "MOCHI_HOST_ADAPTER_#{File.basename(host).upcase.gsub(/[^A-Z0-9]/, "_")}"
    end

    sig { params(path: String, name: String).returns(String) }
    def validate_override(path, name)
      expanded = File.expand_path(path)
      return expanded if File.file?(expanded)
      raise "Mochi setup: #{name} points to missing file #{expanded}; correct the override"
    end

    sig { params(relative: String).returns(T.nilable(String)) }
    def default_resource(relative)
      path = File.join(repo_root, relative)
      File.file?(path) ? path : nil
    end

    sig { returns(String) }
    def repo_root = File.expand_path("../../..", __dir__)

    sig { params(label: String).returns(String) }
    def safe_name(label)
      label.gsub(/[^a-zA-Z0-9_-]/, "_")[0, 48].to_s
    end

    sig { params(ruby_path: String, output_path: String, source_path: T.nilable(String), source_line_offset: Integer, debug: T::Boolean).void }
    def run_mrbc(ruby_path, output_path, source_path, source_line_offset, debug: false)
      stdout, stderr, status = if debug
                                 Open3.capture3(resolve_mrbc, "-g", "-o", output_path, ruby_path)
                               else
                                 Open3.capture3(resolve_mrbc, "-o", output_path, ruby_path)
                               end
      return if status.success?
      message = stderr.empty? ? stdout : stderr
      if source_path
        message = message.gsub(ruby_path, source_path)
        message = adjust_source_line_numbers(message, source_path, source_line_offset)
      end
      raise "mrbc exited with #{status.exitstatus}: #{message.strip}"
    end

    sig { params(message: String, source_path: String, line_offset: Integer).returns(String) }
    def adjust_source_line_numbers(message, source_path, line_offset)
      prefix = "#{source_path}:"
      out = +""
      cursor = 0
      while (idx = message.index(prefix, cursor))
        num_start = idx + prefix.length
        num_end = num_start
        while num_end < message.length
          ch = message[num_end]
          break unless ch && ch >= "0" && ch <= "9"
          num_end += 1
        end
        if num_end > num_start
          out << message[cursor...num_start].to_s
          line_num = message[num_start...num_end].to_i + line_offset - 1
          out << line_num.to_s
          cursor = num_end
        else
          out << message[cursor...num_start].to_s
          cursor = num_start
        end
      end
      out << message[cursor..].to_s
      out
    end

  end
end
