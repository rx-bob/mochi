# typed: true

require "digest/sha1"
require "set"

module Mochi
  module Packaging
    SCHEMA_VERSION = T.let(3, Integer)
    RUNTIME_REQUIRES = T.let(Set.new(["await"]).freeze, T::Set[String])

    class CapabilityOperation
      extend T::Sig
      sig { returns(String) }; attr_reader :name
      sig { returns(String) }; attr_reader :mode
      sig { params(name: String, mode: String).void }
      def initialize(name:, mode:); @name, @mode = name, mode; end
    end

    class CapabilityDefinition
      extend T::Sig
      attr_reader :name, :version, :host, :exporting, :operations, :limit_keys
      sig { params(name: String, version: Integer, host: T.nilable(String), exporting: String, operations: T::Array[CapabilityOperation], limit_keys: T::Array[[String, String]]).void }
      def initialize(name:, version:, host:, exporting:, operations:, limit_keys:); @name, @version, @host, @exporting, @operations, @limit_keys = name, version, host, exporting, operations, limit_keys; end
    end

    CAPABILITY_DEFINITIONS = T.let([
      CapabilityDefinition.new(name: "download", version: 1, host: "mochi-download.js", exporting: "MochiDownload", operations: [CapabilityOperation.new(name: "save", mode: "sync")], limit_keys: [["bytes", "host_file_buffer_bytes"], ["retained_bytes", "host_event_queue_bytes"], ["leases", "host_file_handles"]]),
      CapabilityDefinition.new(name: "time", version: 1, host: "mochi-time.js", exporting: "Time", operations: [CapabilityOperation.new(name: "now", mode: "sync")], limit_keys: []),
      CapabilityDefinition.new(name: "formatting", version: 1, host: "mochi-format.js", exporting: "MochiFormat", operations: [CapabilityOperation.new(name: "format", mode: "sync")], limit_keys: [["cache_entries", "host_format_cache_entries"]]),
      CapabilityDefinition.new(name: "network", version: 1, host: "mochi-fetch.js", exporting: "Mochi.fetch", operations: [CapabilityOperation.new(name: "fetch", mode: "async"), CapabilityOperation.new(name: "cancel", mode: "sync")], limit_keys: [["pending_requests", "host_network_pending_requests"], ["response_bytes", "host_network_response_bytes"], ["response_buffer_bytes", "host_network_buffer_bytes"], ["envelope_bytes", "host_fetch_envelope_bytes"]]),
      CapabilityDefinition.new(name: "layout", version: 1, host: "mochi-layout.js", exporting: "MochiLayout", operations: %w[measure observe cancel].map { |name| CapabilityOperation.new(name: name, mode: "async") }, limit_keys: [["requests", "bindings"]]),
      CapabilityDefinition.new(name: "shortcuts", version: 1, host: "mochi-shortcuts.js", exporting: "MochiShortcuts", operations: %w[register cancel].map { |name| CapabilityOperation.new(name: name, mode: "async") }, limit_keys: [["registrations", "bindings"]]),
      CapabilityDefinition.new(name: "pointer", version: 1, host: "mochi-pointer.js", exporting: "MochiPointer", operations: %w[capture release].map { |name| CapabilityOperation.new(name: name, mode: "sync") }, limit_keys: []),
      CapabilityDefinition.new(name: "drag", version: 1, host: "mochi-drag.js", exporting: "MochiDrag", operations: %w[set_data set_text accept].map { |name| CapabilityOperation.new(name: name, mode: "sync") }, limit_keys: [["payload_bytes", "host_drag_payload_bytes"]]),
      CapabilityDefinition.new(name: "files", version: 1, host: "mochi-files.js", exporting: "MochiFiles", operations: %w[release open close].map { |name| CapabilityOperation.new(name: name, mode: "sync") } + %w[read_next read read_text].map { |name| CapabilityOperation.new(name: name, mode: "async") }, limit_keys: [["handles", "host_file_handles"], ["metadata_bytes", "host_event_args_bytes"], ["readers", "host_file_readers"], ["chunk_bytes", "host_file_chunk_bytes"], ["whole_read_bytes", "host_file_whole_read_bytes"], ["envelope_bytes", "host_fetch_envelope_bytes"]])
    ].freeze, T::Array[CapabilityDefinition])

    class Capability
      extend T::Sig
      attr_reader :name, :version, :host, :operations, :packages, :limit_keys
      sig { params(name: String, version: Integer, host: T.nilable(String), operations: T::Array[CapabilityOperation], packages: T::Array[String], limit_keys: T::Array[[String, String]]).void }
      def initialize(name:, version:, host:, operations:, packages:, limit_keys:); @name, @version, @host, @operations, @packages, @limit_keys = name, version, host, operations, packages, limit_keys; end
    end

    class PackageNode
      extend T::Sig
      attr_reader :id, :kind, :file, :absolute_path, :source_path, :source_line, :source, :line_offset, :exports, :references, :component, :helper, :method_calls
      attr_accessor :dependencies, :resources, :capabilities
      sig { params(id: String, kind: String, file: String, absolute_path: String, source_path: String, source_line: Integer, source: String, line_offset: Integer, exports: T::Array[String], references: T::Array[String], component: T.untyped, helper: T.untyped, dependencies: T::Array[String], resources: T::Array[String], capabilities: T::Array[String], method_calls: T::Array[String]).void }
      def initialize(id:, kind:, file:, absolute_path:, source_path:, source_line:, source:, line_offset:, exports:, references:, component: nil, helper: nil, dependencies: [], resources: [], capabilities: [], method_calls: []); @id, @kind, @file, @absolute_path, @source_path = id, kind, file, absolute_path, source_path; @source_line, @source, @line_offset = source_line, source, line_offset; @exports, @references, @component, @helper, @method_calls = exports, references, component, helper, method_calls; @dependencies, @resources, @capabilities = dependencies, resources, capabilities; end
      sig { returns(T::Boolean) }; def component? = @kind == "component"
      sig { returns(String) }; def location = @source_line <= 0 ? @source_path : "#{@source_path}:#{@source_line}"
    end

    class PackageGraph
      extend T::Sig
      attr_reader :packages, :entry_packages, :order, :component_order, :capabilities
      sig { params(packages: T::Hash[String, PackageNode], entry_packages: T::Array[String], order: T::Array[String], component_order: T::Array[T.untyped], capabilities: T.nilable(T::Hash[String, Capability])).void }
      def initialize(packages:, entry_packages: [], order: [], component_order: [], capabilities: nil)
        @packages, @entry_packages, @order, @component_order = packages, entry_packages, order, component_order
        @capabilities = T.let(capabilities || {}, T::Hash[String, Capability])
      end

      sig { params(source_path: String).returns(String) }; def self.ruby_package_id(source_path) = "ruby:#{normalize_logical_path(source_path)}"
      sig { params(source_path: String).returns(String) }; def self.helper_package_id(source_path) = "helper:#{normalize_logical_path(source_path)}"
      sig { params(tag_name: String).returns(String) }; def self.component_package_id(tag_name) = "component:#{tag_name}"
      sig { params(path: String).returns(String) }; def self.normalize_logical_path(path) = path.tr("\\", "/").delete_prefix("./")
      sig { params(path: String).returns(String) }; def self.normalize_absolute(path) = path.empty? ? "" : File.expand_path(path)

      sig { params(id: String).returns(T.nilable(PackageNode)) }; def package(id) = @packages[id]
      sig { returns(T::Array[PackageNode]) }; def ruby_order = @order.filter_map { |id| node = @packages[id]; node if node && !node.component? }
      sig { params(name: String).returns(T::Boolean) }; def has_capability?(name) = @capabilities.key?(name)
      sig { returns(T::Set[String]) }; def capability_package_ids = @capabilities.values.flat_map(&:packages).to_set

      sig { params(source: String, source_path: String, precomputed: T.nilable(String)).returns([T::Array[TreeSitter::ImportCall], TreeSitter::SourceSymbols]) }
      def self.extract_imports_and_symbols(source, source_path, precomputed = nil)
        if RUBY_ENGINE == "spinel"
          raw = precomputed || Prism::Bridge.mochi_prism_extract_imports_and_symbols(source, source.bytesize)
          if raw.start_with?("ERR\t")
            TreeSitter::ImportsExtractor.parse_bridge_imports(raw, source_path)
          end
          imports = T.let([], T::Array[TreeSitter::ImportCall])
          exports = Set.new
          references = Set.new
          method_calls = Set.new
          lines = raw.split("\n")
          i = 0
          while i < lines.length
            entry = lines[i]
            i += 1
            next if entry.nil? || entry.bytesize < 3
            kind = entry.getbyte(0)
            payload = entry.byteslice(2, entry.bytesize - 2)
            next if payload.nil? || payload.empty?
            if kind == 73 # 'I'
              parts = payload.split("\t", 4)
              imports << TreeSitter::ImportCall.new(parts[0].to_s, parts[3].to_s, parts[1].to_i, parts[2].to_i) if parts.length == 4
            elsif kind == 69 # 'E'
              exports.add(payload)
            elsif kind == 82 # 'R'
              references.add(payload)
            elsif kind == 77 # 'M'
              method_calls.add(payload)
            end
          end
          [imports, TreeSitter::SourceSymbols.new(exports: exports.to_a.sort, references: references.to_a.sort, method_calls: method_calls.to_a.sort)]
        else
          [TreeSitter::ImportsExtractor.extract_import_calls(source, source_path), TreeSitter::SourceSymbolExtractor.extract(source)]
        end
      end

      sig { params(components: T::Array[MochiComponent], prelude_sources: T::Array[PreludeSource], helpers: T::Array[HelperUnit], search_roots: T::Array[String], project_root: T.nilable(String)).returns(PackageGraph) }
      def self.build(components, prelude_sources, helpers, search_roots, project_root = nil)
        packages = {}
        imports_by_id = T.let({}, T::Hash[String, T::Array[TreeSitter::ImportCall]])
        prelude_sources.each do |source|
          id = ruby_package_id(source.source_path)
          imports, symbols = extract_imports_and_symbols(source.source, source.source_path, source.cached_imports_and_symbols)
          imports_by_id[id] = imports
          add_package!(packages, PackageNode.new(id: id, kind: "ruby", file: "ruby-#{Digest::SHA1.hexdigest(id)[0, 12]}.chi", absolute_path: source.absolute_path, source_path: source.source_path, source_line: 1, source: source.source, line_offset: 1, exports: symbols.exports, references: symbols.references, method_calls: symbols.method_calls))
        end
        helper_by_key = {}
        helpers.each do |helper|
          helper_by_key[helper.key] = helper
          id = helper_package_id(helper.origin)
          imports, symbols = extract_imports_and_symbols(helper.source, helper.origin)
          imports_by_id[id] = imports
          add_package!(packages, PackageNode.new(id: id, kind: "ruby", file: helper.key, absolute_path: helper.absolute_path || "", source_path: helper.origin, source_line: 1, source: helper.source, line_offset: 1, exports: symbols.exports, references: symbols.references, helper: helper, method_calls: symbols.method_calls))
        end
        components.each do |component|
          id = component_package_id(component.manifest.tag_name)
          source = component.original_source.empty? ? component.ruby_code : component.original_source
          imports, symbols = extract_imports_and_symbols(source, component.source_path, component.cached_imports_and_symbols)
          imports_by_id[id] = imports
          generated = source == component.ruby_code ? symbols : TreeSitter::SourceSymbolExtractor.extract(component.ruby_code)
          exports = (symbols.exports + [component.manifest.class_name]).uniq.sort
          dependencies = []
          if (helper_key = component.manifest.helper_chi)
            helper = helper_by_key[helper_key]
            raise "Component '#{component.manifest.tag_name}' references missing helper package '#{helper_key}' at #{component.source_path}" unless helper
            dependencies << helper_package_id(helper.origin)
          end
          add_package!(packages, PackageNode.new(id: id, kind: "component", file: component.manifest.chi_file, absolute_path: component.absolute_path, source_path: component.source_path, source_line: component.manifest.source_line, source: source, line_offset: component.source_line_offset, exports: exports, references: (symbols.references + generated.references).uniq, component: component, dependencies: dependencies, resources: component.manifest.style_resource_ids.dup, method_calls: (symbols.method_calls + generated.method_calls).uniq))
        end
        graph = new(packages: packages)
        graph.resolve_dependencies(search_roots, project_root, imports_by_id)
        graph.resolve_entries_and_order(components, project_root)
        graph.resolve_capabilities
        graph.sync_components
        graph
      end

      sig { params(packages: T::Hash[String, PackageNode], node: PackageNode).void }
      def self.add_package!(packages, node)
        if (previous = packages[node.id])
          raise "duplicate package '#{node.id}' at #{previous.location} and #{node.location}"
        end
        packages[node.id] = node
      end

      sig { params(search_roots: T::Array[String], project_root: T.nilable(String), imports_by_id: T.nilable(T::Hash[String, T::Array[TreeSitter::ImportCall]])).void }
      def resolve_dependencies(search_roots, project_root, imports_by_id = nil)
        roots = (search_roots + [project_root].compact).map { |path| self.class.normalize_absolute(path) }.uniq
        export_index = Hash.new { |hash, key| hash[key] = [] }
        path_index = {}
        @packages.each_value do |node|
          node.exports.each { |name| export_index[name] << node }
          path_index[self.class.normalize_absolute(node.absolute_path)] = node unless node.absolute_path.empty?
        end
        @packages.each_value do |node|
          node_imports = (imports_by_id && imports_by_id[node.id]) || TreeSitter::ImportsExtractor.extract_import_calls(node.source, node.source_path)
          node_imports.each do |import|
            target = resolve_import(node, import, roots, path_index)
            node.dependencies << target if target
          end
          node.references.each do |constant|
            owners = (export_index[constant] || []).reject { |owner| owner.id == node.id }.uniq(&:id)
            raise "duplicate Ruby constant '#{constant}' owned by #{owners.map(&:location).sort.join(', ')}; keep one package boundary" if owners.length > 1
            node.dependencies << owners.first.id if owners.one?
          end
          if node.component?
            component_template_text(node.component).each do |text|
              text.scan(/\b[A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*/) do |name|
                [name, name.split("::").first].uniq.each do |reference|
                  owners = (export_index[reference] || []).reject { |owner| owner.id == node.id }.uniq(&:id)
                  raise "duplicate Ruby constant '#{reference}' owned by #{owners.map(&:location).sort.join(', ')}; keep one package boundary" if owners.length > 1
                  node.dependencies << owners.first.id if owners.one?
                end
              end
            end
            tags = node.component.manifest.html_template.scan(/<([A-Za-z][A-Za-z0-9-]*)\b/).flatten.uniq
            tags.each do |tag|
              next if tag == node.component.manifest.tag_name
              child = @packages["component:#{tag}"]
              node.dependencies << child.id if child
            end
          end
          collections = self.class.ruby_package_id("lib/mochi_builtin_collections.rb")
          if @packages.key?(collections) && (node.method_calls & %w[sum min max]).any? && node.id != collections
            node.dependencies << collections
          end
          node.dependencies = node.dependencies.reject { |id| id == node.id }.uniq.sort
        end
      end

      sig { params(component: MochiComponent).returns(T::Array[String]) }
      def component_template_text(component)
        texts = [component.manifest.html_template]
        component.manifest.all_bindings.each do |binding|
          texts << binding.template_text if binding.template_text
          binding.branches.each { |branch| texts << branch.html_template }
          if (rows = binding.each_rows) && rows.respond_to?(:each_template)
            rows.each_template { |fragment| texts << fragment.template }
          end
        end
        T.cast(texts.compact, T::Array[String])
      end

      sig { params(components: T::Array[MochiComponent], project_root: T.nilable(String)).void }
      def resolve_entries_and_order(components, project_root)
        selected = components
        if project_root
          paths = [File.join(project_root, "index.html")] + Dir.glob(File.join(project_root, "public", "**", "*.{html,htm}"))
          html = paths.select { |path| File.file?(path) }.map { |path| File.read(path) }
          unless html.empty?
            roots = components.select do |component|
              tag_name = component.manifest.tag_name
              html.any? { |source| html_contains_tag?(source, tag_name) }
            end
            selected = roots unless roots.empty?
          end
        end
        @entry_packages = selected.map { |component| self.class.component_package_id(component.manifest.tag_name) }.uniq.sort
        # Keep every component and its dependency closure in the package graph.
        # Entry packages decide what mounts first; they do not decide which
        # lazily mounted components are included in the bundle.
        component_packages = @packages.values.select(&:component?).map(&:id).sort
        reachable = reachable_packages(component_packages)
        validate_duplicate_exports!(reachable)
        state = {}
        stack = []
        result = []
        visit = T.let(nil, T.nilable(T.proc.params(id: String).void))
        visit = lambda do |id|
          return if state[id] == 2
          if state[id] == 1
            start = stack.index(id) || 0
            chain = (T.must(stack[start..]) + [id]).map { |member| node = @packages[member]; node ? "#{member} (#{node.location})" : member }
            raise "dependency cycle: #{chain.join(' -> ')}"
          end
          node = @packages[id] || raise("missing dependency package '#{id}'")
          state[id] = 1
          stack << id
          node.dependencies.sort.each { |dependency| visit&.call(dependency) }
          stack.pop
          state[id] = 2
          result << id
        end
        reachable.to_a.sort.each { |id| visit.call(id) }
        @order = result
        @component_order = result.filter_map { |id| node = @packages[id]; node&.component }
      end

      sig { params(reachable: T::Set[String]).void }
      def validate_duplicate_exports!(reachable)
        owners = Hash.new { |hash, key| hash[key] = [] }
        @packages.each_value do |node|
          next unless reachable.include?(node.id)
          node.exports.each { |name| owners[name] << node }
        end
        owners.each do |name, nodes|
          next if nodes.length <= 1
          raise "duplicate Ruby constant '#{name}' owned by #{nodes.map(&:location).sort.join(', ')}; keep one package boundary"
        end
      end

      sig { params(entries: T::Array[String]).returns(T::Set[String]) }
      def reachable_packages(entries)
        seen = Set.new
        pending = entries.dup
        until pending.empty?
          id = pending.pop
          next if seen.include?(id)
          node = @packages[id] || raise("missing dependency package '#{id}'")
          seen.add(id)
          pending.concat(node.dependencies)
        end
        T.cast(seen, T::Set[String])
      end

      sig { void }
      def resolve_capabilities
        reachable = reachable_packages(@packages.values.select(&:component?).map(&:id))
        CAPABILITY_DEFINITIONS.each do |definition|
          active = @packages.values.select do |node|
            reachable.include?(node.id) && (definition.name == "network" ? node.source.include?("Mochi.fetch") || node.source.include?("Mochi.cancel_fetch") : node.exports.include?(definition.exporting))
          end.map(&:id).sort
          next if active.empty?
          @capabilities[definition.name] = Capability.new(name: definition.name, version: definition.version, host: definition.host, operations: definition.operations, packages: active, limit_keys: definition.limit_keys)
        end
      end

      sig { void }
      def sync_components
        @packages.each_value do |node|
          next unless node.component
          closure = reachable_packages([node.id])
          node.capabilities = @capabilities.values.select { |capability| capability.packages.any? { |id| closure.include?(id) } }.map(&:name).uniq.sort
          manifest = node.component.manifest
          manifest.package_id = node.id
          manifest.dependencies = node.dependencies
          manifest.capabilities = node.capabilities
          manifest.formatting = node.capabilities.include?("formatting")
        end
      end

      sig { params(name: String).void }
      def ensure_capability(name)
        return if @capabilities.key?(name)
        definition = CAPABILITY_DEFINITIONS.find { |item| item.name == name }
        return unless definition
        @capabilities[name] = Capability.new(name: definition.name, version: definition.version, host: definition.host, operations: definition.operations, packages: [], limit_keys: definition.limit_keys)
      end

      sig { params(source: String, tag_name: String).returns(T::Boolean) }
      def html_contains_tag?(source, tag_name)
        lower_source = source.downcase
        lower_tag = tag_name.downcase
        tag_len = lower_tag.length
        cursor = 0
        while (idx = lower_source.index("<", cursor))
          pos = idx + 1
          while pos < lower_source.length
            ch = lower_source[pos]
            break unless ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\f" || ch == "\v"
            pos += 1
          end
          if lower_source[pos, tag_len] == lower_tag
            after = lower_source[pos + tag_len]
            return true if after == " " || after == "\t" || after == "\n" || after == "\r" || after == "\f" || after == "\v" || after == "/" || after == ">"
          end
          cursor = idx + 1
        end
        false
      end

      sig { params(node: PackageNode, import: TreeSitter::ImportCall, roots: T::Array[String], path_index: T.nilable(T::Hash[String, PackageNode])).returns(T.nilable(String)) }
      def resolve_import(node, import, roots, path_index = nil)
        relative = import.method == "require_relative" || import.path.start_with?("./", "../")
        names = [import.path]
        names << "#{import.path}.rb" unless import.path.end_with?(".rb")
        candidates = names.flat_map do |name|
          bases = relative ? [node.absolute_path.empty? ? Dir.pwd : File.dirname(node.absolute_path)] : roots + (node.absolute_path.empty? ? [] : [File.dirname(node.absolute_path)])
          bases.map { |base| File.expand_path(name, base) }
        end
        resolved = candidates.filter_map do |candidate|
          absolute = self.class.normalize_absolute(candidate)
          found = if path_index
                    path_index[absolute]
                  else
                    @packages.values.find { |package| !package.absolute_path.empty? && self.class.normalize_absolute(package.absolute_path) == absolute }
                  end
          if found&.id == node.id && node.component && node.component.manifest.helper_chi
            node.dependencies.find { |dependency| dependency.start_with?("helper:") } || found.id
          else
            found&.id
          end
        end.uniq
        raise "ambiguous Ruby dependency '#{import.path}' at #{node.source_path}:#{import.line}: #{resolved.sort.join(', ')}" if resolved.length > 1
        return resolved.first if resolved.one?
        if import.method == "require" && %w[json time].include?(import.path)
          builtin_id = self.class.ruby_package_id("lib/mochi_builtin_#{import.path}.rb")
          return builtin_id if @packages.key?(builtin_id)
        end
        return nil if import.method == "require" && RUNTIME_REQUIRES.include?(import.path)
        raise "missing Ruby dependency '#{import.path}' required at #{node.source_path}:#{import.line}"
      end
    end
  end
end
