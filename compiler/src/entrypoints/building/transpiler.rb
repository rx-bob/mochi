# typed: strict

require "digest/sha1"
require "sorbet-runtime"
require_relative "../../mochi_cmp"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/imports_extractor"
require_relative "../../tree-sitter/instance_var_analyzer"
require_relative "../../tree-sitter/method_body_extractor"
require_relative "../../tree-sitter/property_extractor"
require_relative "../../tree-sitter/source_slicer"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/template_expression"
require_relative "../../webcomponents/ruby_binding_rewriter"
require_relative "../../webcomponents/component_generator"
require_relative "../../webcomponents/style_composer"
require_relative "trace_helper"

module Mochi
  class Compiler
    extend T::Sig
    include TraceHelper
    MAX_TRACKED_IVARS = 256
    BINDING_LITERALS = T.let(%w[true false nil self].freeze, T::Array[String])

    sig { params(verbose: T::Boolean, capacity_config_path: T.nilable(String), coverage: T::Boolean, inspector: T::Boolean).void }
    def initialize(verbose: false, capacity_config_path: nil, coverage: false, inspector: false)
      @verbose = T.let(verbose, T::Boolean)
      @capacity_config_path = T.let(capacity_config_path, T.nilable(String))
      @coverage = T.let(coverage, T::Boolean)
      @inspector = T.let(inspector, T::Boolean)
    end

    sig { params(input_dir: String, output_dir: String, builder_man: BuilderMan, project_dir: T.nilable(String), asset_root: T.nilable(String), trace: T.nilable(BuildTrace), sequence_id: Integer).void }
    def transpile_directory(input_dir, output_dir, builder_man, project_dir: nil, asset_root: nil, trace: nil, sequence_id: 1)
      input_prefix = File.expand_path(input_dir) + "/"
      components = T.let([], T::Array[MochiComponent])
      helpers = T.let([], T::Array[HelperUnit])
      prelude_sources = T.let([], T::Array[PreludeSource])
      trace_slice(trace, "ProcessComponents", sequence_id) do
        builder_man.staged_ruby_source_paths.each do |path|
          next unless path.start_with?(input_prefix) && path.end_with?(".rb")
          source = builder_man.staged_ruby_source(path) || File.read(path)
          display_path = self.class.source_display_path(path, input_dir)
          result = transpile_file(source, File.expand_path(path), 1, display_path)
          if result.components.empty?
            prelude_sources << PreludeSource.new(absolute_path: File.expand_path(path), source_path: display_path, source: source) unless source.strip.empty?
          else
            components.concat(result.components)
            helpers << T.must(result.helper) if result.helper
          end
        end
      end

      resources = T.let([], T::Array[PackageResource])
      if project_dir
        root = asset_root || project_dir
        scan_paths = builder_man.staged_ruby_source_paths
        index_path = File.join(root, "index.html")
        scan_paths << index_path if File.file?(index_path)
        scan_paths.concat(Dir.glob(File.join(root, "public", "**", "*.{html,htm}")).select { |path| File.file?(path) })
        resources = IconAssetCollector.new(File.join(root, "icons")).collect(scan_paths.uniq.sort, builder_man.staged_ruby_sources)
      end

      compiler = MrbcCompiler.new(capacity_config_path: @capacity_config_path,
        inspector: @inspector, coverage: @coverage)
      trace_slice(trace, "EmitBytecode", sequence_id) do
        compiler.compile_graph(components, output_dir, prelude_sources, helpers.compact, resources, false,
          [input_dir, project_dir].compact, asset_root || project_dir)
      end
      compiler.validate_emitted_resources!
      compiler.warnings.each { |warning| warn("Warning: #{warning}") }
      compiler.advisory_warnings.each { |warning| warn("Warning: #{warning}") }
    end

    sig { params(path: String, input_dir: String).returns(String) }
    def self.source_display_path(path, input_dir)
      expanded_input = File.expand_path(input_dir)
      expanded_path = File.expand_path(path)
      prefix = expanded_input + "/"
      expanded_path.start_with?(prefix) ? File.join(File.basename(expanded_input), expanded_path.delete_prefix(prefix)) : expanded_path
    end

    sig { params(source: String, index: Integer, absolute_path: String, source_path: T.nilable(String)).returns(T.nilable(MochiComponent)) }
    def transpile_component(source, index, absolute_path, source_path = nil)
      transpile_file(source, absolute_path, index, source_path).components.first
    end

    sig { params(source: String, absolute_path: String, index: Integer, source_path: T.nilable(String)).returns(TranspileFileResult) }
    def transpile_file(source, absolute_path, index = 1, source_path = nil)
      parser = TreeSitter::RubyParser.new
      tree = parser.parse(source)
      root = tree.root_node
      display_path = source_path || absolute_path
      validate_supported_ruby!(root, source, display_path)
      declarations = TreeSitter::ClassExtractor.extract_class_decls(root)
      classes = declarations.select(&:class?)
      components = discover_components(classes, display_path)
      return TranspileFileResult.new([], nil) if components.empty?
      validate_component_declarations(components, classes, display_path)

      only_component = T.must(components.first) if components.length == 1
      legacy = components.length == 1 && classes.none? do |item|
        !same_declaration?(item, T.must(only_component)) && !range_contains?(T.must(only_component), item)
      end
      helper = nil
      unless legacy
        helper_source = TreeSitter::SourceSlicer.remove_ranges(source, components.map(&:range))
        unless helper_source.strip.empty?
          digest = Digest::SHA1.hexdigest(display_path.gsub("\\", "/"))[0, 12]
          helper = HelperUnit.new(key: "mochi-helpers-#{digest}.chi", source: helper_source, origin: display_path, absolute_path: absolute_path)
        end
      end
      imports = TreeSitter::ImportsExtractor.extract_imports(root)
      output = components.each_with_index.map do |declaration, offset|
        component_source = legacy ? source : component_source_for(source, declaration, declarations)
        template_free = if legacy
                          ranges = TreeSitter::MethodBodyExtractor.method_ranges_from_class(declaration.node, %w[html css])
                          TreeSitter::SourceSlicer.remove_ranges(source, ranges)
                        else
                          component_source_for(source, declaration, declarations, %w[html css])
                        end
        transpile_class(declaration, component_source, template_free, helper&.key, root, source,
          absolute_path, display_path, legacy ? 1 : source_line(source, declaration.wrapper_start_byte), index + offset)
      end
      TranspileFileResult.new(output, helper)
    ensure
      tree&.close
      parser&.close
    end

    private

    sig { params(node: TreeSitter::Node, source: String, path: String, method_name: T.nilable(String)).void }
    def validate_supported_ruby!(node, source, path, method_name = nil)
      current_method = method_name
      if %w[method singleton_method].include?(node.type)
        current_method = node.child_by_field_name("name")&.text || method_name
      end
      if node.type == "subshell"
        line = node.start_point.row + 1
        snippet = source.byteslice(node.start_byte, [node.end_byte - node.start_byte, 40].min).to_s.inspect
        context = current_method ? " inside method '#{current_method}'" : ""
        raise "Ruby backtick command execution is not supported at #{path}:#{line}#{context}: #{snippet}; the browser VM cannot start a shell process"
      end
      node.each_named_child { |child| validate_supported_ruby!(child, source, path, current_method) }
    end

    sig { params(classes: T::Array[TreeSitter::ClassDecl], path: String).returns(T::Array[TreeSitter::ClassDecl]) }
    def discover_components(classes, path)
      tagged = classes.select(&:component?)
      if tagged.empty?
        with_html = classes.find(&:has_html)
        raise "Component '#{with_html.name}' defines an html method but no @tag_name at #{with_html.location(path)}" if with_html
        return []
      end
      tagged.each do |declaration|
        tag = T.must(declaration.tag_name)
        raise "Component '#{declaration.name}' has invalid @tag_name '#{tag}' at #{declaration.location(path)}: custom element tag names must contain a hyphen" unless tag.include?("-")
        raise "Component '#{declaration.name}' defines @tag_name but no html method at #{declaration.location(path)}" unless declaration.has_html
      end
      tagged
    end

    sig { params(components: T::Array[TreeSitter::ClassDecl], declarations: T::Array[TreeSitter::ClassDecl], path: String).void }
    def validate_component_declarations(components, declarations, path)
      components.each do |component|
        same_name = declarations.select { |item| item.qualified_name == component.qualified_name }
        if same_name.length > 1
          raise "Component class '#{component.qualified_name}' is reopened at #{same_name.map { |item| item.location(path) }.join(', ')}; keep a component class in one declaration"
        end
        if (outer = components.find { |candidate| range_contains?(candidate, component) })
          raise "Component '#{component.name}' is nested inside component '#{outer.name}' at #{component.location(path)}"
        end
      end
      components.group_by(&:tag_name).each do |tag, items|
        next if items.length < 2
        raise "Duplicate component tag '#{tag}' at #{items.map { |item| item.location(path) }.join(' and ')}"
      end
      components.group_by(&:simple_name).each do |name, items|
        next if items.length < 2
        raise "Duplicate component class '#{name}' at #{items.map { |item| item.location(path) }.join(' and ')}"
      end
    end

    sig { params(declaration: TreeSitter::ClassDecl, component_source: String, source_without_templates: String, helper_key: T.nilable(String), root: TreeSitter::Node, source: String, absolute_path: String, display_path: String, source_line_offset: Integer, index: Integer).returns(MochiComponent) }
    def transpile_class(declaration, component_source, source_without_templates, helper_key, root, source, absolute_path, display_path, source_line_offset, index)
      class_name = declaration.simple_name
      methods = TreeSitter::MethodBodyExtractor.extract_method_bodies_from_class(declaration.node, class_name, source)
      html_method = methods["html"]
      raise "Component '#{class_name}' defines @tag_name but no html method at #{declaration.location(display_path)}" unless html_method
      ivars = TreeSitter::InstanceVarAnalyzer.analyze_class(declaration.node).map(&:name).reject { |name| name == "@tag_name" }.uniq
      if ivars.length > MAX_TRACKED_IVARS
        raise "Component '#{class_name}' declares #{ivars.length} instance variables, exceeding the GVM limit of #{MAX_TRACKED_IVARS}"
      end
      html = html_method.raw_string || TreeSitter::StringExtractor.extract_raw_string_from_def_body(html_method.body, "html")
      css_method = methods["css"]
      css = css_method ? (css_method.raw_string || TreeSitter::StringExtractor.extract_raw_string_from_def_body(css_method.body, "css")) : ""
      props = TreeSitter::PropertyExtractor.extract_props_from_class(declaration.node, display_path).map do |prop|
        PropDescriptor.new(name: prop.name, type: prop.type, required: prop.required, default: prop.has_default?, default_code: prop.default_code, source_file: display_path, source_line: prop.line)
      end
      event_declarations = TreeSitter::PropertyExtractor.extract_events_from_class(declaration.node, display_path)
      if !event_declarations.empty? && methods.key?("emit")
        raise "Component '#{class_name}' declares child events and cannot define a method named emit at #{declaration.location(display_path)}"
      end
      emits = event_declarations.map do |event|
        payload = event.payload.map { |field| EventPayloadDescriptor.new(name: field.name, type: field.type) }
        ComponentEventDescriptor.new(name: event.name, payload: payload, source_file: display_path, source_line: event.line)
      end
      composition = StyleComposer.new(component_name: class_name, source_path: absolute_path, display_path: display_path).compose(css)
      locator = TemplateSourceLocator.new(source, display_path, html_method.raw_string_start || 0, html_method.raw_string_end || source.bytesize)
      expression_parser = TemplateExpressionParser.new(locator)

      template_free = source_without_templates
      generator = ComponentGenerator.new
      manifest = generator.generate(class_name, T.must(declaration.tag_name), composition.css,
        html, props: props, emits: emits, method_names: methods.keys,
        source_path: absolute_path, display_path: display_path, expression_parser: expression_parser)
      manifest_untyped = T.unsafe(manifest)
      manifest_untyped.helper_chi = helper_key
      manifest_untyped.source_file = display_path
      manifest_untyped.source_line = declaration.line
      manifest_untyped.style_resources = composition.resources
      manifest_untyped.method_lines = methods.transform_values(&:start_line)
      manifest.all_events.each do |event|
        action_span = event.actions.first&.span
        manifest_untyped.method_lines[event.method_sym] = action_span.line if action_span
      end
      readers = TreeSitter::MethodBodyExtractor.extract_attribute_readers_from_class(declaration.node)
      validate_binding_methods(class_name, manifest.all_bindings, methods.keys, readers, manifest.all_events)
      rows = manifest.all_bindings.filter_map { |binding| binding.each_rows if binding.each_rows.is_a?(EachRowTemplate) }
      row_methods = EachMethodGenerator.generated_attribute_method_names(rows)
      validate_row_expressions(class_name, rows, methods.keys + row_methods, readers)
      rewritten = RubyBindingRewriter.rewrite(template_free, class_name, manifest, methods)
      result = MochiComponent.new(absolute_path: absolute_path, name: class_name,
        imports: TreeSitter::ImportsExtractor.extract_imports(root), ruby_code: rewritten,
        manifest: manifest, html: manifest_untyped.html_template, css: composition.css,
        class_line: declaration.line, source_path: display_path, source_line_offset: source_line_offset)
      result.original_source = component_source
      result
    end

    sig { params(class_name: String, bindings: T::Array[BindingDescriptor], method_names: T::Array[String], readers: T::Set[String], events: T::Array[EventDescriptor]).void }
    def validate_binding_methods(class_name, bindings, method_names, readers, events)
      readable = method_names.to_set | readers
      expressions = bindings.filter_map(&:getter_expr)
      events.each do |event|
        next if event.method_sym.start_with?("__mochi_each_")
        event.actions.each do |action|
          action.args.each { |arg| expressions << arg.value.to_s if arg.kind == "expr" && arg.value }
        end
      end
      expressions.each do |expression|
        name = expression.strip
        next unless /\A[a-z_][a-zA-Z0-9_]*[?!]?\z/.match?(name)
        next if BINDING_LITERALS.include?(name) || readable.include?(name) || name.start_with?("__mochi_")
        raise "Component '#{class_name}' binds undefined method '#{name}' in #{expression.inspect}; use '@#{name}' for an instance variable"
      end
    end

    sig { params(class_name: String, rows: T::Array[EachRowTemplate], method_names: T::Array[String], readers: T::Set[String]).void }
    def validate_row_expressions(class_name, rows, method_names, readers)
      readable = method_names.to_set | readers
      rows.each do |root_row|
        root_row.each_template do |row|
          if row.is_a?(EachRowTemplate) && row.key_expression
            validate_row_expression(class_name, row.key_expression, row.scope_names, readable)
          end
          row.conditionals.each do |conditional|
            conditional.conditions.each { |condition| validate_row_expression(class_name, condition, row.scope_names, readable) if condition }
          end
          row.bindings.each { |binding| validate_row_expression(class_name, binding.expression, row.scope_names, readable) }
          row.events.each do |event|
            scope_names = event.scope.flat_map { |entry| [entry.item_name, entry.index_name, "index"] }.uniq
            event.args.each do |argument|
              validate_row_expression(class_name, argument.value.to_s, scope_names, readable) if argument.kind == "expr"
            end
          end
        end
      end
    end

    sig { params(class_name: String, expression: String, scope_names: T::Array[String], readable: T::Set[String]).void }
    def validate_row_expression(class_name, expression, scope_names, readable)
      source = expression.strip
      source = source.delete_prefix("!").strip while source.start_with?("!")
      return if source.empty? || source.start_with?("@", "!", "$") || BINDING_LITERALS.include?(source)
      match = /\A([a-z_][a-zA-Z0-9_]*[?!]?)(.*)\z/m.match(source)
      return unless match
      name = T.must(match[1])
      return if name == "self" || scope_names.include?(name) || readable.include?(name) || name.start_with?("__mochi_")
      raise "Component '#{class_name}' list row uses undefined name '#{name}' in #{expression.inspect}; use a loop name, @ivar, or component method"
    end

    sig { params(source: String, declaration: TreeSitter::ClassDecl, declarations: T::Array[TreeSitter::ClassDecl], methods_to_remove: T::Array[String]).returns(String) }
    def component_source_for(source, declaration, declarations, methods_to_remove = [])
      start_byte = declaration.wrapper_start_byte
      end_byte = declaration.wrapper_end_byte
      region = source.byteslice(start_byte, [end_byte - start_byte, 0].max).to_s
      removals = declarations.filter_map do |other|
        next if same_declaration?(other, declaration)
        next if other.start_byte < start_byte || other.end_byte > end_byte
        next if range_contains?(declaration, other) || range_contains?(other, declaration)
        [other.start_byte - start_byte, other.end_byte - start_byte]
      end
      removals.concat(TreeSitter::MethodBodyExtractor.method_ranges_from_class(declaration.node, methods_to_remove).map do |left, right|
        [T.must(left) - start_byte, T.must(right) - start_byte]
      end)
      TreeSitter::SourceSlicer.remove_ranges(region, removals)
    end

    sig { params(left: TreeSitter::ClassDecl, right: TreeSitter::ClassDecl).returns(T::Boolean) }
    def same_declaration?(left, right) = left.start_byte == right.start_byte && left.end_byte == right.end_byte

    sig { params(outer: TreeSitter::ClassDecl, inner: TreeSitter::ClassDecl).returns(T::Boolean) }
    def range_contains?(outer, inner)
      !same_declaration?(outer, inner) && inner.start_byte >= outer.start_byte && inner.end_byte <= outer.end_byte
    end

    sig { params(source: String, offset: Integer).returns(Integer) }
    def source_line(source, offset) = source.byteslice(0, [offset, 0].max).to_s.count("\n") + 1
  end
end
