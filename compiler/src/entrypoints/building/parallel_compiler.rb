# typed: true

require "digest/sha1"
require "fileutils"
require "json"
require "sorbet-runtime"
require_relative "../../html/goose_html"
require_relative "../../html/html_dom"
require_relative "../../html/html_attributes"
require_relative "../../html/each_row_compiler"
require_relative "../../html/template_attributes"
require_relative "../../gvm/manifest_serializer"
require_relative "../../gvm/mrbc_compiler"
require_relative "../../gvm/package_graph"
require_relative "../../sorbet/type_stripper"
require_relative "../../gvm/computed_source"

module Mochi
  # Parallel fork-pool runner for ProcessComponents + mrbc bytecode emission.
  # Activates only on Spinel native builds when MRBC override, typecheck, and
  # coverage are off. Produces byte-for-byte identical bundles to the serial path.
  class ParallelCompiler
    extend T::Sig
    COMPONENTS_DIR = T.let("components", String)
    SLOT_CAP = T.let(8 * 1024 * 1024, Integer)
    WORKERS = T.let(4, Integer)

    sig do
      params(
        compiler: Compiler,
        paths: T::Array[String],
        input_dir: String,
        output_dir: String,
        builder_man: BuilderMan,
        project_dir: T.nilable(String),
        asset_root: T.nilable(String),
        capacity_config_path: T.nilable(String),
        capacity_artifacts: T.nilable(CapacityArtifactBuilder::Artifacts),
        capacity_config: T.nilable(CapacityConfig),
        inspector: T::Boolean
      ).returns(T::Boolean)
    end
    def self.run(compiler, paths, input_dir, output_dir, builder_man,
      project_dir:, asset_root:, capacity_config_path:, capacity_artifacts:, capacity_config:, inspector:)
      return false unless RUBY_ENGINE == "spinel" && ENV["MRBC"].nil? && paths.length >= 16

      mrbc = MrbcCompiler.new(
        capacity_config_path: capacity_config_path,
        inspector: inspector,
        coverage: false,
        capacity_artifacts: capacity_artifacts,
        capacity_config: capacity_config
      )
      mrbc.resolve_mrbc
      components_dir = File.join(output_dir, COMPONENTS_DIR)
      FileUtils.mkdir_p(components_dir)

      return false unless MrbcBridge.mochi_mrbc_ensure_init == 1

      # LPT greedy bin-packing by source bytesize across WORKERS cores.
      input_prefix = File.expand_path(input_dir) + "/"
      items = T.let([], T::Array[[String, String, String]])
      paths.each do |path|
        next unless path.start_with?(input_prefix) && path.end_with?(".rb")
        src = builder_man.staged_ruby_source(path) || File.read(path)
        display_path = Compiler.source_display_path(path, input_dir)
        items << [path, display_path, src]
      end
      return false if items.length < 16

      env_w = ENV["MOCHI_PAR_WORKERS"]
      nworkers = env_w ? env_w.to_i : 8
      nworkers = 1 if nworkers < 1
      nworkers = 16 if nworkers > 16
      nworkers = items.length if items.length < nworkers
      order = items.each_with_index.sort_by { |it, _i| -it[2].bytesize }.map(&:last)
      buckets = Array.new(nworkers) { T.let([], T::Array[Integer]) }
      loads = Array.new(nworkers, 0)
      order.each do |idx|
        best = 0
        w = 1
        while w < nworkers
          best = w if loads[w] < loads[best]
          w += 1
        end
        T.must(buckets[best]) << idx
        loads[best] = T.must(loads[best]) + T.must(items[idx])[2].bytesize + 2048
      end

      total_shm = nworkers * SLOT_CAP
      shm = FileOpsBridge.mochi_shm_alloc(total_shm)
      return false unless shm

      pids = T.let([], T::Array[Integer])
      fork_ok = T.let(true, T::Boolean)
      w = 0
      while w < nworkers
        pid = FileOpsBridge.mochi_fork_proc
        if pid < 0
          fork_ok = false
          break
        end
        if pid == 0
          slot_off = w * SLOT_CAP
          slot_end = slot_off + SLOT_CAP
          begin
            records = T.let([], T::Array[T::Hash[String, T.untyped]])
            dj_blob = +""
            bucket = T.must(buckets[w])
            bi = 0
            while bi < bucket.length
              item = T.must(items[T.must(bucket[bi])])
              bi += 1
              path = item[0]
              item_dp = item[1]
              item_src = item[2]
              abs_path = File.expand_path(path)
              res = compiler.transpile_file(item_src, abs_path, 1, item_dp)
              if res.components.empty?
                next if item_src.strip.empty?
                pkg_id = Packaging::PackageGraph.ruby_package_id(item_dp)
                chi_file = "ruby-#{Digest::SHA1.hexdigest(pkg_id)[0, 12]}.chi"
                out_chi = File.join(components_dir, chi_file)
                compile_chi_or_raise!(item_src, item_dp, 1, out_chi)
                records << {
                  "k" => "p",
                  "ap" => abs_path,
                  "dp" => item_dp,
                  "cf" => chi_file,
                  "cs" => res.cached_imports_and_symbols.to_s
                }
              else
                if (helper = res.helper)
                  out_h = File.join(components_dir, helper.key)
                  compile_chi_or_raise!(helper.source, helper.origin, 1, out_h)
                  records << {
                    "k" => "h",
                    "key" => helper.key,
                    "origin" => helper.origin,
                    "ap" => helper.absolute_path.to_s,
                    "src" => helper.source,
                    "cs" => Prism::Bridge.mochi_prism_extract_imports_and_symbols(helper.source, helper.source.bytesize)
                  }
                end
                res.components.each do |comp|
                  m = T.unsafe(comp.manifest)
                  out_c = File.join(components_dir, m.chi_file)
                  compile_chi_or_raise!(comp.ruby_code, item_dp, comp.source_line_offset, out_c)
                  orig = comp.original_source.empty? ? comp.ruby_code : comp.original_source
                  gen_sym = if orig == comp.ruby_code
                              nil
                            else
                              Prism::Bridge.mochi_prism_extract_symbols(comp.ruby_code, comp.ruby_code.bytesize)
                            end
                  saved_helper = m.helper_chi
                  m.helper_chi = nil
                  desc_json = ManifestSerializer.component_descriptor(m, coverage: false)
                  m.helper_chi = saved_helper
                  dj_off = dj_blob.bytesize
                  dj_blob << desc_json
                  style_list = m.style_resources.map do |r|
                    { "id" => r.id, "kind" => r.kind, "text" => r.text, "sp" => r.source_path }
                  end
                  bool_props = m.props.filter_map do |pr|
                    nm = pr.name.gsub("_", "-")
                    nm if HtmlAttributes.kind(nm) == "boolean"
                  end
                  tmpl_texts = collect_template_texts(comp)
                  records << {
                    "k" => "c",
                    "ap" => comp.absolute_path,
                    "dp" => comp.source_path,
                    "tag" => m.tag_name,
                    "cls" => m.class_name,
                    "cf" => m.chi_file,
                    "hc" => saved_helper,
                    "sl" => m.source_line,
                    "slo" => comp.source_line_offset,
                    "cl" => comp.class_line,
                    "cs" => comp.cached_imports_and_symbols.to_s,
                    "gs" => gen_sym,
                    "sr" => style_list,
                    "bp" => bool_props,
                    "ht" => m.html_template,
                    "tt" => tmpl_texts,
                    "do" => dj_off,
                    "dl" => desc_json.bytesize,
                    "orig_idx" => bucket[bi - 1]
                  }
                end
              end
            end
            payload = JSON.generate(records)
            meta_off = slot_off + 16
            dj_base = meta_off + payload.bytesize + 1
            if FileOpsBridge.mochi_shm_write_str(shm, slot_end, meta_off, payload, payload.bytesize) == 0 &&
               FileOpsBridge.mochi_shm_write_str(shm, slot_end, dj_base, dj_blob, dj_blob.bytesize) == 0
              FileOpsBridge.mochi_shm_write_u32(shm, slot_off + 4, payload.bytesize)
              FileOpsBridge.mochi_shm_write_u32(shm, slot_off + 8, dj_blob.bytesize)
              FileOpsBridge.mochi_shm_write_u32(shm, slot_off, 1)
              FileOpsBridge.mochi_child_exit(0)
            else
              FileOpsBridge.mochi_shm_write_u32(shm, slot_off, 3)
              FileOpsBridge.mochi_child_exit(1)
            end
          rescue => _e
            FileOpsBridge.mochi_shm_write_u32(shm, slot_off, 2)
            FileOpsBridge.mochi_child_exit(1)
          end
        end
        pids << pid
        w += 1
      end

      # Overlap parent I/O (core runtime assets, entry page, static assets, icons)
      # while the forked workers transpile components and compile .chi bytecode.
      mrbc.copy_core_runtime_assets(output_dir)
      if project_dir
        root_dir = asset_root || project_dir
        if File.expand_path(root_dir) != File.expand_path(output_dir)
          idx_src = File.join(root_dir, "index.html")
          if File.file?(idx_src)
            idx_dst = File.join(output_dir, "index.html")
            FileUtils.cp(idx_src, idx_dst) if FileOpsBridge.mochi_clone_file(idx_src, idx_dst) != 0
          end
          pub_src = File.join(root_dir, "public")
          if File.directory?(pub_src)
            pub_dst = File.join(output_dir, "public")
            FileUtils.rm_rf(pub_dst) if File.exist?(pub_dst)
            FileUtils.cp_r(pub_src, pub_dst) if FileOpsBridge.mochi_clone_file(pub_src, pub_dst) != 0
          end
          Dir.children(root_dir).each do |entry|
            s_path = File.join(root_dir, entry)
            next unless File.file?(s_path) && BuildMain::STATIC_ASSET_EXTS.include?(File.extname(entry).downcase)
            d_path = File.join(output_dir, entry)
            FileUtils.cp(s_path, d_path) if FileOpsBridge.mochi_clone_file(s_path, d_path) != 0
          end
        end
      end
      resources = T.let([], T::Array[PackageResource])
      if project_dir
        root = asset_root || project_dir
        scan_paths = builder_man.staged_ruby_source_paths
        index_path = File.join(root, "index.html")
        scan_paths << index_path if File.file?(index_path)
        scan_paths.concat(Dir.glob(File.join(root, "public", "**", "*.{html,htm}")).select { |p| File.file?(p) })
        resources = IconAssetCollector.new(File.join(root, "icons")).collect(scan_paths.uniq.sort, builder_man.staged_ruby_sources)
      end

      all_ok = fork_ok
      pids.each do |pid|
        st = FileOpsBridge.mochi_wait_proc(pid)
        all_ok = false if st != 0
      end

      if !all_ok
        FileOpsBridge.mochi_shm_free(shm, total_shm)
        return false
      end

      # Parse all worker payloads from shared memory.
      prelude_records = T.let([], T::Array[T::Hash[String, T.untyped]])
      helper_records = T.let([], T::Array[T::Hash[String, T.untyped]])
      comp_records = T.let([], T::Array[T::Hash[String, T.untyped]])
      w = 0
      while w < nworkers
        slot_off = w * SLOT_CAP
        status = FileOpsBridge.mochi_shm_read_u32(shm, slot_off)
        if status != 1
          FileOpsBridge.mochi_shm_free(shm, total_shm)
          return false
        end
        meta_len = FileOpsBridge.mochi_shm_read_u32(shm, slot_off + 4)
        meta_off = slot_off + 16
        dj_base = meta_off + meta_len + 1
        json_str = FileOpsBridge.mochi_shm_read_cstr(shm, meta_off)
        dj_all = FileOpsBridge.mochi_shm_read_cstr(shm, dj_base)
        parsed = JSON.parse(json_str)
        parsed.each do |rec|
          case rec["k"]
          when "p" then prelude_records << rec
          when "h" then helper_records << rec
          when "c"
            rec["dj"] = dj_all.byteslice(rec["do"].to_i, rec["dl"].to_i).to_s
            comp_records << rec
          end
        end
        w += 1
      end
      FileOpsBridge.mochi_shm_free(shm, total_shm)

      # Sort back into deterministic input path order (matching serial ProcessComponents).
      prelude_records.sort_by! { |r| r["dp"].to_s }
      helper_records.sort_by! { |r| r["origin"].to_s }
      comp_records.sort_by! { |r| [r["orig_idx"].to_i, r["cl"].to_i, r["tag"].to_s] }

      # Icons already collected above in parallel with forked workers.

      # Reconstruct lightweight PreludeSource / HelperUnit / MochiComponent stubs for PackageGraph.
      preludes = prelude_records.map do |r|
        dp = r["dp"].to_s
        ap = r["ap"].to_s
        src = builder_man.staged_ruby_source(ap) || File.read(ap)
        PreludeSource.new(absolute_path: ap, source_path: dp, source: src, cached_imports_and_symbols: r["cs"].to_s)
      end
      helpers = helper_records.map do |r|
        HelperUnit.new(key: r["key"].to_s, source: r["src"].to_s, origin: r["origin"].to_s, absolute_path: r["ap"].to_s)
      end
      style_all = T.let([], T::Array[PackageResource])
      components = comp_records.map do |r|
        sres = T.let([], T::Array[PackageResource])
        r["sr"].each do |sr|
          pr = PackageResource.new(id: sr["id"].to_s, kind: sr["kind"].to_s, text: sr["text"], source_path: sr["sp"])
          sres << pr
          style_all << pr
        end
        m = ComponentManifest.new(
          tag_name: r["tag"].to_s,
          class_name: r["cls"].to_s,
          chi_file: r["cf"].to_s,
          html_template: r["ht"].to_s,
          css: "",
          bindings: [],
          helper_chi: r["hc"],
          source_file: r["dp"].to_s,
          source_line: r["sl"].to_i,
          style_resources: sres
        )
        src = builder_man.staged_ruby_source(r["ap"].to_s) || ""
        comp = MochiComponent.new(
          absolute_path: r["ap"].to_s,
          name: r["cls"].to_s,
          imports: [],
          ruby_code: src,
          manifest: m,
          html: r["ht"].to_s,
          css: "",
          class_line: r["cl"].to_i,
          source_path: r["dp"].to_s,
          source_line_offset: r["slo"].to_i
        )
        comp.original_source = src
        comp.cached_imports_and_symbols = r["cs"].to_s
        comp
      end

      # Build PackageGraph using precomputed imports/symbols (ZERO extra Prism parses!).
      graph = build_graph_fast(components, preludes, helpers, comp_records, helper_records,
        [input_dir, project_dir].compact, asset_root || project_dir)

      # Remove any unreachable prelude .chi files emitted speculatively.
      reachable_files = graph.ruby_order.map(&:file).to_set
      prelude_records.each do |r|
        cf = r["cf"].to_s
        next if reachable_files.include?(cf)
        p = File.join(components_dir, cf)
        File.delete(p) if File.file?(p)
      end

      # Prepare boolean_props map for ComponentPropAttributes patching.
      boolean_props = T.let({}, T::Hash[String, T::Array[String]])
      comp_records.each do |r|
        bp = r["bp"]
        boolean_props[r["tag"].to_s] = bp if bp && !bp.empty?
      end
      comp_rec_by_tag = T.let({}, T::Hash[String, T::Hash[String, T.untyped]])
      comp_records.each { |r| comp_rec_by_tag[r["tag"].to_s] = r }

      # Splice package/helper_chi/dependencies/capabilities/formatting into each descriptor JSON
      # preserving exact key order (zero JSON.parse for components without boolean-prop children!).
      FileOpsBridge.mochi_write_files_batch_reset
      graph.component_order.each do |comp|
        m = T.unsafe(comp.manifest)
        rec = T.must(comp_rec_by_tag[m.tag_name])
        desc_json = rec["dj"].to_s
        if !boolean_props.empty? && needs_bool_prop_patch?(rec, boolean_props)
          desc_json = patch_bool_props_in_json(desc_json, boolean_props)
        end
        marker = %("chi_file":#{JSON.generate(m.chi_file)})
        idx = desc_json.b.index(marker)
        if idx
          insert_at = idx + marker.bytesize
          ins = +""
          ins << %',"package":' << JSON.generate(m.package_id) if m.package_id
          ins << %',"helper_chi":' << JSON.generate(m.helper_chi) if m.helper_chi
          ins << %',"dependencies":' << JSON.generate(m.dependencies.sort) unless m.dependencies.empty?
          ins << %',"capabilities":' << JSON.generate(m.capabilities.sort) unless m.capabilities.empty?
          ins << %',"formatting":true' if m.formatting
          desc_json = desc_json.byteslice(0, insert_at).to_s + ins + desc_json.byteslice(insert_at, desc_json.bytesize - insert_at).to_s
        end
        desc_path = File.join(components_dir, "#{m.tag_name}.json")
        FileOpsBridge.mochi_write_files_batch_add(desc_path, desc_json, desc_json.bytesize)
      end
      env_wt = ENV["MOCHI_WRITE_THREADS"]
      wthreads = env_wt ? env_wt.to_i : 2
      wrc = FileOpsBridge.mochi_write_files_batch_run(wthreads)
      FileOpsBridge.mochi_write_files_batch_reset
      raise "Failed to write component descriptors" if wrc != 0

      # Copy remaining host adapters (core runtime assets already cloned during worker wait),
      # emit style/icon resources, write entry manifest.
      mrbc.copy_runtime_assets(output_dir, graph, false, inspector ? mrbc.resolve_inspector_source : nil,
        skip_validation: true, skip_core_copies: true)
      package_resources = mrbc.collect_resources(components, resources)
      mrbc.emit_resource_files(package_resources, output_dir)
      manifest_path = File.join(output_dir, "mochi-manifest.json")
      cap_cfg = capacity_config || CapacityConfig.default
      File.write(manifest_path, ManifestSerializer.entry_manifest(
        components: graph.component_order,
        graph: graph,
        resources: package_resources,
        capacity_profile: cap_cfg.profile_json,
        capacity_values: cap_cfg.values,
        prelude_file: nil,
        format_host: (fh = mrbc.format_host_path) ? File.basename(fh) : nil,
        inspector_host: (ih = mrbc.inspector_host_path) ? File.basename(ih) : nil,
        wasm_file: (wf = mrbc.wasm_path) ? File.basename(wf) : nil,
        js_file: (jf = mrbc.js_path) ? File.basename(jf) : nil,
        loader_file: (lf = mrbc.loader_path) ? File.basename(lf) : nil
      ))
      mrbc.validate_emitted_resources!
      mrbc.warnings.each { |warning| warn("Warning: #{warning}") }
      mrbc.advisory_warnings.each { |warning| warn("Warning: #{warning}") }
      true
    end

    sig { params(source: String, src_name: String, line_offset: Integer, output_path: String).void }
    def self.compile_chi_or_raise!(source, src_name, line_offset, output_path)
      prepared = SorbetTypeStripper.strip(source)
      prepared = ComputedSource.prepare(prepared, src_name, line_offset)
      blanked = Prism::Bridge.mochi_prism_gvm_prepare_blanked(prepared, prepared.bytesize)
      raise "REDO\t#{blanked}" if blanked.start_with?("REDO\t")
      code = blanked.byteslice(3, blanked.bytesize - 3).to_s
      rc = MrbcBridge.mochi_mrbc_compile_to_chi(code, code.bytesize, src_name, output_path, 1)
      raise "mrbc failed (#{rc}): #{MrbcBridge.mochi_mrbc_last_error}" if rc != 0
    end

    sig { params(comp: MochiComponent).returns(T::Array[String]) }
    def self.collect_template_texts(comp)
      texts = [comp.manifest.html_template]
      comp.manifest.all_bindings.each do |binding|
        texts << binding.template_text if binding.template_text
        binding.branches.each { |branch| texts << branch.html_template }
        if (rows = binding.each_rows) && rows.respond_to?(:each_template)
          rows.each_template { |fragment| texts << fragment.template }
        end
      end
      texts.compact
    end

    sig { params(raw: String).returns([T::Array[String], T::Array[String]]) }
    def self.parse_symbols_only(raw)
      refs = Set.new
      calls = Set.new
      lines = raw.split("\n")
      i = 0
      while i < lines.length
        entry = lines[i]
        i += 1
        next if entry.nil? || entry.bytesize < 3
        kind = entry.getbyte(0)
        payload = entry.byteslice(2, entry.bytesize - 2)
        next if payload.nil? || payload.empty?
        refs.add(payload) if kind == 82
        calls.add(payload) if kind == 77
      end
      [refs.to_a, calls.to_a]
    end

    sig do
      params(
        components: T::Array[MochiComponent],
        preludes: T::Array[PreludeSource],
        helpers: T::Array[HelperUnit],
        comp_records: T::Array[T::Hash[String, T.untyped]],
        helper_records: T::Array[T::Hash[String, T.untyped]],
        search_roots: T::Array[String],
        project_root: T.nilable(String)
      ).returns(Packaging::PackageGraph)
    end
    def self.build_graph_fast(components, preludes, helpers, comp_records, helper_records, search_roots, project_root)
      packages = T.let({}, T::Hash[String, Packaging::PackageNode])
      imports_by_id = T.let({}, T::Hash[String, T::Array[TreeSitter::ImportCall]])
      preludes.each do |source|
        id = Packaging::PackageGraph.ruby_package_id(source.source_path)
        imports, symbols = Packaging::PackageGraph.extract_imports_and_symbols(source.source, source.source_path, source.cached_imports_and_symbols)
        imports_by_id[id] = imports
        Packaging::PackageGraph.add_package!(packages, Packaging::PackageNode.new(
          id: id, kind: "ruby", file: "ruby-#{Digest::SHA1.hexdigest(id)[0, 12]}.chi",
          absolute_path: source.absolute_path, source_path: source.source_path, source_line: 1,
          source: source.source, line_offset: 1, exports: symbols.exports,
          references: symbols.references, method_calls: symbols.method_calls
        ))
      end
      helper_by_key = {}
      helpers.each_with_index do |helper, hi|
        helper_by_key[helper.key] = helper
        hrec = T.must(helper_records[hi])
        id = Packaging::PackageGraph.helper_package_id(helper.origin)
        imports, symbols = Packaging::PackageGraph.extract_imports_and_symbols(helper.source, helper.origin, hrec["cs"].to_s)
        imports_by_id[id] = imports
        Packaging::PackageGraph.add_package!(packages, Packaging::PackageNode.new(
          id: id, kind: "ruby", file: helper.key, absolute_path: helper.absolute_path || "",
          source_path: helper.origin, source_line: 1, source: helper.source, line_offset: 1,
          exports: symbols.exports, references: symbols.references, helper: helper, method_calls: symbols.method_calls
        ))
      end
      extra_texts = T.let({}, T::Hash[String, T::Array[String]])
      components.each_with_index do |component, ci|
        rec = T.must(comp_records[ci])
        id = Packaging::PackageGraph.component_package_id(component.manifest.tag_name)
        imports, symbols = Packaging::PackageGraph.extract_imports_and_symbols(component.original_source, component.source_path, rec["cs"].to_s)
        imports_by_id[id] = imports
        gs = rec["gs"]
        if gs
          gen_refs, gen_calls = parse_symbols_only(gs.to_s)
          refs = (symbols.references + gen_refs).uniq
          calls = (symbols.method_calls + gen_calls).uniq
        else
          refs = symbols.references
          calls = symbols.method_calls
        end
        exports = (symbols.exports + [component.manifest.class_name]).uniq.sort
        deps = []
        if (hk = component.manifest.helper_chi)
          helper = helper_by_key[hk]
          raise "Component '#{component.manifest.tag_name}' references missing helper package '#{hk}' at #{component.source_path}" unless helper
          deps << Packaging::PackageGraph.helper_package_id(helper.origin)
        end
        extra_texts[id] = rec["tt"] || [component.manifest.html_template]
        Packaging::PackageGraph.add_package!(packages, Packaging::PackageNode.new(
          id: id, kind: "component", file: component.manifest.chi_file,
          absolute_path: component.absolute_path, source_path: component.source_path,
          source_line: component.manifest.source_line, source: component.original_source,
          line_offset: component.source_line_offset, exports: exports, references: refs,
          component: component, dependencies: deps, resources: component.manifest.style_resource_ids.dup,
          method_calls: calls
        ))
      end
      graph = Packaging::PackageGraph.new(packages: packages)
      # Inline resolve_dependencies with extra_texts so we don't need deserialized BindingDescriptors.
      roots = (search_roots + [project_root].compact).map { |p| Packaging::PackageGraph.normalize_absolute(p) }.uniq
      export_index = Hash.new { |h, k| h[k] = [] }
      path_index = {}
      packages.each_value do |node|
        node.exports.each { |name| export_index[name] << node }
        path_index[Packaging::PackageGraph.normalize_absolute(node.absolute_path)] = node unless node.absolute_path.empty?
      end
      collections = Packaging::PackageGraph.ruby_package_id("lib/mochi_builtin_collections.rb")
      packages.each_value do |node|
        node_imports = imports_by_id[node.id] || []
        node_imports.each do |import|
          target = graph.resolve_import(node, import, roots, path_index)
          node.dependencies << target if target
        end
        node.references.each do |constant|
          owners = (export_index[constant] || []).reject { |o| o.id == node.id }.uniq(&:id)
          raise "duplicate Ruby constant '#{constant}' owned by #{owners.map(&:location).sort.join(', ')}; keep one package boundary" if owners.length > 1
          node.dependencies << owners.first.id if owners.one?
        end
        if node.component?
          (extra_texts[node.id] || []).each do |text|
            text.scan(/\b[A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*/) do |name|
              [name, name.split("::").first].uniq.each do |reference|
                owners = (export_index[reference] || []).reject { |o| o.id == node.id }.uniq(&:id)
                raise "duplicate Ruby constant '#{reference}' owned by #{owners.map(&:location).sort.join(', ')}; keep one package boundary" if owners.length > 1
                node.dependencies << owners.first.id if owners.one?
              end
            end
          end
          tags = node.component.manifest.html_template.scan(/<([A-Za-z][A-Za-z0-9-]*)\b/).flatten.uniq
          tags.each do |tag|
            next if tag == node.component.manifest.tag_name
            child = packages["component:#{tag}"]
            node.dependencies << child.id if child
          end
        end
        if packages.key?(collections) && (node.method_calls & %w[sum min max]).any? && node.id != collections
          node.dependencies << collections
        end
        node.dependencies = node.dependencies.reject { |i| i == node.id }.uniq.sort
      end
      graph.resolve_entries_and_order(components, project_root)
      graph.resolve_capabilities
      graph.sync_components
      graph
    end

    sig { params(rec: T::Hash[String, T.untyped], boolean_props: T::Hash[String, T::Array[String]]).returns(T::Boolean) }
    def self.needs_bool_prop_patch?(rec, boolean_props)
      texts = rec["tt"] || [rec["ht"].to_s]
      boolean_props.each_key do |tag|
        needle = "<#{tag}"
        texts.each { |t| return true if t.include?(needle) }
      end
      false
    end

    sig { params(desc_json: String, boolean_props: T::Hash[String, T::Array[String]]).returns(String) }
    def self.patch_bool_props_in_json(desc_json, boolean_props)
      doc = JSON.parse(desc_json)
      changed = resolve_bool_props_hash(doc["html_template"].to_s, doc["bindings"] || [], EachRowDomContext.new, boolean_props)
      changed ? JSON.generate(doc) : desc_json
    end

    sig { params(html: String, bindings: T::Array[T.untyped], context: EachRowDomContext, props: T::Hash[String, T::Array[String]]).returns(T::Boolean) }
    def self.resolve_bool_props_hash(html, bindings, context, props)
      changed = T.let(false, T::Boolean)
      root = EachRowCompiler.fragment_root(html, context)
      bindings.each do |b|
        if b["kind"] == "attr" && (name = b["attr_name"]) && root
          path = b["path"] || []
          node = path.reduce(root) { |cur, idx| T.unsafe(cur)&.children&.[](idx) }
          names = props[T.unsafe(node)&.name.to_s]
          if names&.include?(name) && b["attr_kind"] != "text"
            b["attr_kind"] = "text"
            changed = true
          end
        end
        (b["branches"] || []).each do |br|
          ctx = EachRowDomContext.new(tag: br["context_tag"] || "body", namespace: br["context_namespace"] || "html")
          changed = resolve_bool_props_hash(br["html_template"].to_s, br["bindings"] || [], ctx, props) || changed
        end
        rows = b["each_rows"]
        changed = resolve_bool_props_rows(rows, props) || changed if rows
      end
      changed
    end

    sig { params(row: T::Hash[String, T.untyped], props: T::Hash[String, T::Array[String]]).returns(T::Boolean) }
    def self.resolve_bool_props_rows(row, props)
      changed = T.let(false, T::Boolean)
      tmpl = row["template"].to_s
      slots = []
      TemplateAttributes.scan(tmpl).each do |attr|
        names = props[attr.tag.downcase]
        next unless names&.include?(attr.name.downcase)
        slots.concat(EachRowCompiler.slots_in(attr.value(tmpl)))
      end
      unless slots.empty?
        (row["bindings"] || []).each do |rb|
          if slots.include?(rb["slot"]) && rb["kind"] == "attr" && rb["attr_kind"] != "text"
            rb["attr_kind"] = "text"
            changed = true
          end
        end
      end
      (row["children"] || []).each { |ch| changed = resolve_bool_props_rows(ch, props) || changed }
      (row["conditionals"] || []).each do |cond|
        (cond["branches"] || []).each { |br| changed = resolve_bool_props_rows(br, props) || changed }
      end
      changed
    end
  end
end
