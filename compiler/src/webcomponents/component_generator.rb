# typed: strict

require "sorbet-runtime"
require_relative "../html/html_binding_extractor"
require_relative "../html/event_argument"
require_relative "../html/event_action"
require_relative "../html/event_argument_extractor"
require_relative "../html/template_attributes"
require_relative "../html/dom_attributes"
require_relative "../html/html_attributes"
require_relative "../html/each_processor"
require_relative "../html/each_row_compiler"
require_relative "../html/html_binding_extractor"
require_relative "../html/template_expression"
require_relative "../html/attribute_hash_extractor"
require_relative "../html/attribute_conditional_extractor"
require_relative "binding_manifest"
require_relative "ruby_binding_rewriter"

module Mochi
  class ConditionalIds
    extend T::Sig
    sig { returns(Integer) }
    attr_reader :next_id
    sig { params(next_id: Integer).void }
    def initialize(next_id = 0); @next_id = next_id; end
    sig { returns(Integer) }
    def take
      id = @next_id
      @next_id += 1
      id
    end
  end

  class ComponentGenerator
    extend T::Sig
    sig { void }
    def initialize
      @next_action_id = T.let(0, Integer)
    end

    sig { params(mochi_cmp_name: String, tag_name: String, css: String, html: String, props: T::Array[PropDescriptor], emits: T::Array[ComponentEventDescriptor], method_names: T::Array[String], source_path: T.nilable(String), display_path: T.nilable(String), expression_parser: T.nilable(TemplateExpressionParser), dom_context: EachRowDomContext, row_ids: T.nilable(EachRowIds), conditional_ids: T.nilable(ConditionalIds), compose_styles: T::Boolean).returns(ComponentManifest) }
    def generate(mochi_cmp_name, tag_name, css, html, props: [], emits: [], method_names: [], source_path: nil, display_path: nil, expression_parser: nil, dom_context: EachRowDomContext.new, row_ids: nil, conditional_ids: nil, compose_styles: true)
      template_parser = expression_parser || TemplateExpressionParser.new
      html = TemplateExpressionParser.escape_literal_braces(html)
      shared_row_ids = row_ids || EachRowIds.new(0)
      shared_conditional_ids = conditional_ids || ConditionalIds.new
      hash_result = AttributeHashExtractor.process(html, template_parser)
      attribute_conditional_result = AttributeConditionalExtractor.process(hash_result.html, template_parser)
      html = attribute_conditional_result.html
      conditional_result = ConditionalProcessor.process(html)
      html = conditional_result.html
      each_result = EachProcessor.process(html, shared_row_ids.next_id)
      allocated_id = each_result.each_blocks.map(&:id).max
      shared_row_ids.next_id = [shared_row_ids.next_id, allocated_id + 1].max if allocated_id
      html = each_result.html
      scanned_attrs = TemplateAttributes.scan(html)
      bound_attrs = scanned_attrs.select { |attribute| attribute.name.start_with?("bind:") }
      normalized_bindings = {}
      bound_attrs.each do |attribute|
        value = attribute.value(html).strip
        normalized = if value.start_with?("{") && value.end_with?("}")
                       value
                     elsif /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(value)
                       "{#{value}}"
                     else
                       value
                     end
        normalized_bindings[attribute.start] = %(#{attribute.name}="#{normalized}")
      end
      extraction_html = normalized_bindings.empty? ? html : TemplateAttributes.rewrite(html, normalized_bindings)
      extracted = TreeSitter::HTMLBindingExtractor.extract(template_parser.html_safe(extraction_html), dom_context)
      _rewritten_events, calls = EventArgumentExtractor.rewrite(html, template_parser.locator, template_parser) { |call| call.method_name }
      event_bindings = extracted.bindings.select { |binding| binding.attr_name&.start_with?("on") }
      descriptors = []
      events = []
      replacements = {}
      ref_names = []
      scanned_attrs.select { |attribute| attribute.name == "ref" }.each do |attribute|
        value = attribute.value(html).strip
        raise "ref must be a static name, got #{value.inspect}" if value.empty? || value.include?("{")
        raise "ref name must start with a letter or underscore and contain only letters, digits, and underscores, got #{value.inspect}" unless /\A[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(value)
        raise "duplicate ref #{value.inspect} in one component" if ref_names.include?(value)
        ref_names << value
        replacements[attribute.start] = %(data-mochi-ref="#{value}")
      end
      ordinary_bindings = extracted.bindings.reject { |binding| binding.attr_name&.start_with?("on") || binding.attr_name&.start_with?("bind:") }
      ordinary_bindings.each do |binding|
        context = binding.type == "attribute" ? "attribute" : "text"
        scanned = template_parser.scan(binding.expression, context)
        any_trusted = scanned.any? { |candidate| TemplateExpressionParser.trusted_markup_source(candidate.source) }
        scanned.each do |expression|
          index = descriptors.length
          trusted_source = TemplateExpressionParser.trusted_markup_source(expression.source)
          if trusted_source && binding.type == "attribute"
            raise TemplateExpressionError.new("Mochi.raw is only supported in text content, not in the #{binding.attr_name} attribute", expression.span)
          end
          before = binding.expression.byteslice(0, [expression.template_start, 0].max).to_s.strip
          after = binding.expression.byteslice(expression.template_end, [binding.expression.bytesize - expression.template_end, 0].max).to_s.strip
          standalone = before.empty? && after.empty?
          has_trusted = !trusted_source.nil? || any_trusted
          kind = if binding.type == "attribute"
                   "attr"
                 elsif standalone && trusted_source
                   "html"
                 elsif has_trusted
                   "text_html"
                 else
                   "text"
                 end
          descriptors << BindingDescriptor.new(id: index, path: binding.path, kind: kind,
            getter_sym: "__mochi_bind_#{index}", attr_name: binding.attr_name,
            attr_kind: binding.attr_name ? HtmlAttributes.kind(T.must(binding.attr_name)) : nil,
            template_text: binding.expression, getter_expr: trusted_source || expression.source,
            template_start: expression.template_start, template_end: expression.template_end,
            scope: expression.scope, span: expression.span, trusted_markup: !trusted_source.nil?)
        end
      end
      bound_source_bindings = extracted.bindings.select { |binding| binding.attr_name&.start_with?("bind:") }
      bound_source_by_name = T.let(Hash.new { |hash, name| hash[name] = [] }, T::Hash[String, T::Array[TreeSitter::PathBinding]])
      bound_source_for_attribute = T.let({}, T::Hash[Integer, TreeSitter::PathBinding])
      bound_source_bindings.each { |binding| T.must(bound_source_by_name[T.must(binding.attr_name)]) << binding }
      bound_attrs.each do |attribute|
        property = attribute.name.delete_prefix("bind:")
        value = attribute.value(html).strip
        normalized_value = if value.start_with?("{") && value.end_with?("}")
                             value
                           elsif /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(value)
                             "{#{value}}"
                           else
                             value
                           end
        expression = value.start_with?("{") && value.end_with?("}") ? value[1...-1].to_s.strip : value
        source_binding = T.must(bound_source_by_name[attribute.name]).shift
        next unless source_binding
        bound_source_for_attribute[attribute.start] = source_binding
        unless %w[value checked].include?(property)
          template_parser.scan(normalized_value, "attribute").each do |binding_expression|
            index = descriptors.length
            descriptors << BindingDescriptor.new(id: index, path: source_binding.path, kind: "attr", getter_sym: "__mochi_bind_#{index}", attr_name: property, attr_kind: HtmlAttributes.kind(property), template_text: normalized_value, getter_expr: binding_expression.source, template_start: binding_expression.template_start, template_end: binding_expression.template_end, scope: binding_expression.scope, span: binding_expression.span)
          end
          replacements[attribute.start] = %(#{property}="#{normalized_value}")
          next
        end
        raise "bind:#{property} requires an instance variable, got #{expression}" unless /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(expression)
        property_expression = BoundProperty.expression(value, property, template_parser)
        index = descriptors.length
        setter = "__mochi_set_#{expression.delete_prefix("@").gsub(/[^a-zA-Z0-9_]/, "_")}"
        descriptors << BindingDescriptor.new(id: index, path: source_binding.path, kind: "prop", getter_sym: "__mochi_bind_#{index}", attr_name: property, getter_expr: expression, template_text: "{#{expression}}", setter_sym: setter, template_start: property_expression.template_start, template_end: property_expression.template_end, scope: property_expression.scope, span: property_expression.span)
        event_name = property == "checked" || attribute.tag.downcase == "select" ? "change" : "input"
        events << EventDescriptor.new(path: source_binding.path, event: event_name, method_sym: setter)
        replacements[attribute.start] = %(#{property}="{#{expression}}" data-mochi-#{event_name}="#{setter}")
      end
      event_attributes = scanned_attrs.select { |attribute| attribute.name.downcase.start_with?("on") }
      calls.each_with_index do |call, index|
        attribute = event_attributes[index]
        path_binding = event_bindings[index]
        next unless attribute && path_binding
        name = call.event
        arguments = call.arguments.map { |argument| EventArgumentDescriptor.parse(argument) }
        setter_event = events.find { |event| !event.component && event.event == name && event.path == path_binding.path && event.method_sym.start_with?("__mochi_set_") }
        arguments.each do |argument|
          next if setter_event
          next unless argument.kind == "expr"
          expression = argument.value.to_s.strip
          next if expression.empty? || descriptors.any? { |binding| binding.kind == "expr" && binding.getter_expr == expression }
          id = descriptors.length
          descriptors << BindingDescriptor.new(id: id, path: path_binding.path, kind: "expr", getter_sym: "__mochi_bind_#{id}", template_text: expression, getter_expr: expression)
        end
        method_sym = call.method_name
        actions = []
        if setter_event
          setter = descriptors.find { |binding| binding.setter_sym == setter_event.method_sym && binding.path == setter_event.path }
          if setter
            actions << EventAction.new(kind: "set", target: setter.getter_expr, property: setter.attr_name, span: setter.span)
            actions << EventAction.new(kind: "call", target: call.method_name, args: arguments, span: call.span)
            method_sym = "__mochi_action_#{@next_action_id}"
            @next_action_id += 1
            events.delete(setter_event)
            bound_attr = bound_attrs.find do |attribute|
              property = attribute.name.delete_prefix("bind:")
              source = bound_source_for_attribute[attribute.start]
              property == setter.attr_name && source&.path == setter.path
            end
            replacements[bound_attr.start] = %(#{setter.attr_name}="{#{setter.getter_expr}}") if bound_attr
          end
        end
        events << EventDescriptor.new(path: path_binding.path, event: name, method_sym: method_sym, args: setter_event ? [] : arguments, component: call.component?, modifiers: call.modifiers, actions: actions, span: call.span)
        replacement = +""
        unless arguments.empty? || setter_event
          json = EventArgumentDescriptor.array_json(arguments).gsub("&", "&amp;").gsub('"', "&quot;").gsub("<", "&lt;").gsub(">", "&gt;").gsub("{", "&#123;").gsub("}", "&#125;")
          replacement = %(data-mochi-args-#{name}="#{json}")
        end
        replacements[attribute.start] = replacement
      end
      conditional_paths = conditional_result.conditionals.empty? ? {} : conditional_anchor_paths(html, dom_context)
      next_binding_id = descriptors.length
      root_conditionals = conditional_result.conditionals.reject do |block|
        conditional_result.conditionals.any? { |other| !other.equal?(block) && other.contains?(block) }
      end.sort_by(&:start_pos)
      root_conditionals.each do |block|
        local_id = block.id
        path = conditional_paths[local_id]
        next unless path
        block.id = shared_conditional_ids.take
        html = html.gsub("if-anchor-#{local_id}", "if-anchor-#{block.id}")
        parent_id = next_binding_id
        next_binding_id += 1
        branch_context = EachRowCompiler.context_for_marker(html, "if-anchor-#{block.id}", dom_context, template_parser)
        branch_descriptors = block.branches.map do |branch|
          span = template_parser.locator&.locate_branch(branch.condition || branch.content)
          branch_manifest = T.unsafe(generate(mochi_cmp_name, tag_name, "", branch.content,
            method_names: method_names, expression_parser: template_parser, dom_context: branch_context,
            row_ids: shared_row_ids, conditional_ids: shared_conditional_ids))
          next_binding_id = reassign_binding_ids(branch_manifest.bindings, next_binding_id)
          ConditionalBranchDescriptor.new(html_template: branch_manifest.html_template, bindings: branch_manifest.bindings,
            events: branch_manifest.events, context_tag: branch_context.tag, context_namespace: branch_context.namespace,
            span: span, condition: branch.condition)
        end
        first_template = branch_descriptors.first&.html_template || ""
        condition_span = template_parser.locator&.locate(block.condition || "")
        descriptors << BindingDescriptor.new(id: parent_id, path: path, kind: "cond", getter_sym: "__mochi_bind_#{parent_id}", getter_expr: "__mochi_cond_#{block.id}", template_text: first_template, branches: branch_descriptors, span: condition_span)
      end
      each_paths = each_result.each_blocks.empty? ? {} : each_anchor_paths(html, dom_context)
      each_result.each_blocks.reject do |block|
        each_result.each_blocks.any? { |other| !other.equal?(block) && other.contains?(block) }
      end.sort_by(&:start_pos).each do |block|
        path = each_paths[block.id]
        next unless path
        parser = template_parser
        context = EachRowCompiler.context_for_marker(html, "each-anchor-#{block.id}", dom_context, parser)
        row = EachRowCompiler.compile(block, parser, context, shared_row_ids)
        row.all_events.each do |event|
          events << EventDescriptor.new(path: path, event: event.event, method_sym: event.wrapper_sym, args: event.args, component: event.component, modifiers: event.modifiers, actions: event.actions, span: event.span)
          unless method_names.empty? || method_names.include?(event.handler) || event.handler.start_with?("__mochi_")
            raise "Component '#{mochi_cmp_name}' has an undefined event handler: on#{event.event}=\"{#{event.handler}}\""
          end
        end
        index_name = block.loop_def.index_name
        loop_meta = index_name ? "#{block.loop_def.item_name},#{index_name}" : block.loop_def.item_name
        parent_id = descriptors.length
        getter = "__mochi_each_#{row.block_id}_rows"
        descriptors << BindingDescriptor.new(id: parent_id, path: path, kind: "each", getter_sym: getter, getter_expr: getter, attr_name: loop_meta, template_text: row.template, each_rows: row)
      end
      template = TemplateAttributes.rewrite_appending(html, replacements)
      template = template_parser.html_safe(template)
      template = place_event_attributes(template, events, dom_context)
      template = defer_svg_attributes(template, descriptors, dom_context)
      template = template.gsub("\uE000", "{").gsub("\uE001", "}")
      unless method_names.empty?
        events.each do |event|
          next if event.method_sym.start_with?("__mochi_") || method_names.include?(event.method_sym)
          raise "Component '#{mochi_cmp_name}' has an undefined event handler: on#{event.event}=\"{#{event.method_sym}}\""
        end
      end
      descriptors = descriptors.each_with_index.sort_by { |binding, index| [binding.path, index] }.map(&:first)
      reassign_binding_ids(descriptors, 0)
      manifest = ComponentManifest.new(tag_name: tag_name, class_name: mochi_cmp_name, chi_file: "#{tag_name}.chi", html_template: template, css: css, bindings: descriptors, events: events, props: props, emits: emits, attribute_conditionals: attribute_conditional_result.conditionals, attribute_hashes: hash_result.hashes)
      if source_path && compose_styles
        composition = StyleComposer.new(component_name: mochi_cmp_name, source_path: source_path, display_path: display_path).compose(css)
        T.unsafe(manifest).css = composition.css
        T.unsafe(manifest).style_resources = composition.resources
      end
      manifest
    end

    sig { params(template: String, events: T::Array[EventDescriptor], context: EachRowDomContext).returns(String) }
    def place_event_attributes(template, events, context)
      return template if events.empty? || events.all? { |event| event.method_sym.start_with?("__mochi_each_") }
      if RUBY_ENGINE == "spinel"
        spec = +""
        events.each do |event|
          next if event.method_sym.start_with?("__mochi_each_")
          spec << event.path.join(",") << "\t" << event.event << "\t" << event.method_sym << "\t" << event.modifiers.join(",") << "\n"
        end
        return template if spec.empty?
        ctx_tag = context.tag
        ctx_ns = context.namespace
        return GooseHtmlBridge.mochi_goose_html_place_events(template, template.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize, spec, spec.bytesize)
      end
      root = EachRowCompiler.fragment_root(template, context)
      return template unless root
      events.each do |event|
        next if event.method_sym.start_with?("__mochi_each_")
        node = root
        event.path.each do |child_index|
          children = node.children.to_a
          node = children.fetch(child_index)
        end
        handler_attribute = "data-mochi-#{event.event}"
        node.remove_attribute(handler_attribute)
        node[handler_attribute] = event.method_sym
        next if event.modifiers.empty?
        modifiers_attribute = "data-mochi-modifiers-#{event.event}"
        node.remove_attribute(modifiers_attribute)
        node[modifiers_attribute] = event.modifiers.join(",")
      end
      root.inner_html
    end

    sig { params(ruby_code: String, class_name: String, manifest: T.untyped, methods: T::Hash[String, RubyDef]).returns(String) }
    def rewrite_ruby(ruby_code, class_name, manifest, methods)
      RubyBindingRewriter.rewrite(ruby_code, class_name, manifest, methods)
    end

    private

    sig { params(template: String, bindings: T::Array[BindingDescriptor], context: EachRowDomContext).returns(String) }
    def defer_svg_attributes(template, bindings, context)
      return template unless context.namespace == "svg" || template.include?("<svg") || template.include?("<SVG")
      if RUBY_ENGINE == "spinel"
        spec = +""
        bindings.each do |binding|
          next unless binding.kind == "attr" && binding.attr_name
          spec << binding.path.join(",") << "\t" << binding.attr_name.to_s << "\n"
        end
        return template if spec.empty?
        ctx_tag = context.tag
        ctx_ns = context.namespace
        serialized = GooseHtmlBridge.mochi_goose_html_defer_svg(template, template.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize, spec, spec.bytesize)
        return template if serialized == template
        return serialized unless serialized.include?("data-mochi-args-")
        replacements = {}
        TemplateAttributes.scan(serialized).each do |attribute|
          next unless attribute.name.start_with?("data-mochi-args-")
          value = attribute.value(serialized)
          escaped = value.gsub("{", "&#123;").gsub("}", "&#125;")
          next if escaped == value
          quote = attribute.quote ? attribute.quote.chr : '"'
          replacements[attribute.start] = "#{attribute.name}=#{quote}#{escaped}#{quote}"
        end
        return replacements.empty? ? serialized : TemplateAttributes.rewrite(serialized, replacements)
      end
      root = EachRowCompiler.fragment_root(template, context)
      return template unless root
      changed = defer_svg_node(root, [], context.namespace, bindings)
      return template unless changed
      serialized = root.inner_html
      replacements = {}
      TemplateAttributes.scan(serialized).each do |attribute|
        next unless attribute.name.start_with?("data-mochi-args-")
        value = attribute.value(serialized)
        escaped = value.gsub("{", "&#123;").gsub("}", "&#125;")
        next if escaped == value
        quote = attribute.quote ? attribute.quote.chr : '"'
        replacements[attribute.start] = "#{attribute.name}=#{quote}#{escaped}#{quote}"
      end
      TemplateAttributes.rewrite(serialized, replacements)
    end

    sig { params(node: T.untyped, path: T::Array[Integer], namespace: String, bindings: T::Array[BindingDescriptor]).returns(T::Boolean) }
    def defer_svg_node(node, path, namespace, bindings)
      tag = node.name.downcase
      namespace = "svg" if tag == "svg"
      changed = T.let(false, T::Boolean)
      if namespace == "svg"
        attrs = DomAttributes.read(node)
        names = bindings.filter_map do |binding|
          binding.attr_name if binding.kind == "attr" && binding.path == path
        end.uniq
        names.each do |name|
          value = attrs[name]
          next unless value
          node.remove_attribute(name)
          node["data-mochi-svg-#{name.downcase}"] = value
          changed = true
        end
      end
      namespace = "html" if tag == "foreignobject"
      node.children.each_with_index do |child, index|
        changed = defer_svg_node(child, path + [index], namespace, bindings) || changed
      end
      changed
    end

    sig { params(html: String, context: EachRowDomContext).returns(T::Hash[Integer, T::Array[Integer]]) }
    def conditional_anchor_paths(html, context)
      if RUBY_ENGINE == "spinel"
        ctx_tag = context.tag
        ctx_ns = context.namespace
        raw = GooseHtmlBridge.mochi_goose_html_anchor_paths(html, html.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize, 0)
        return parse_anchor_paths(raw)
      end
      body = EachRowCompiler.fragment_root(html, context)
      paths = T.let({}, T::Hash[Integer, T::Array[Integer]])
      walk = T.let(nil, T.nilable(T.proc.params(node: T.untyped, path: T::Array[Integer]).void))
      walk = lambda do |node, path|
        marker = node.name == "#comment" ? node.to_html.delete_prefix("<!--").delete_suffix("-->") : node.name
        if (match = /\A(?:mochi-template-)?if-anchor-(\d+)\z/.match(marker))
          paths[match[1].to_i] = path
        end
        node.children.each_with_index { |child, index| walk&.call(child, path + [index]) }
      end
      body&.children&.each_with_index { |child, index| walk.call(child, [index]) }
      paths
    end

    sig { params(html: String, context: EachRowDomContext).returns(T::Hash[Integer, T::Array[Integer]]) }
    def each_anchor_paths(html, context)
      if RUBY_ENGINE == "spinel"
        ctx_tag = context.tag
        ctx_ns = context.namespace
        raw = GooseHtmlBridge.mochi_goose_html_anchor_paths(html, html.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize, 1)
        return parse_anchor_paths(raw)
      end
      body = EachRowCompiler.fragment_root(html, context)
      paths = T.let({}, T::Hash[Integer, T::Array[Integer]])
      walk = T.let(nil, T.nilable(T.proc.params(node: T.untyped, path: T::Array[Integer]).void))
      walk = lambda do |node, path|
        marker = node.name == "#comment" ? node.to_html.delete_prefix("<!--").delete_suffix("-->") : node.name
        if (match = /\A(?:mochi-template-)?each-anchor-(\d+)\z/.match(marker))
          paths[match[1].to_i] = path
        end
        node.children.each_with_index { |child, index| walk&.call(child, path + [index]) }
      end
      body&.children&.each_with_index { |child, index| walk.call(child, [index]) }
      paths
    end

    sig { params(raw: String).returns(T::Hash[Integer, T::Array[Integer]]) }
    def parse_anchor_paths(raw)
      paths = T.let({}, T::Hash[Integer, T::Array[Integer]])
      return paths if raw.empty?
      lines = raw.split("\n")
      idx = 0
      while idx < lines.length
        entry = lines[idx]
        idx += 1
        next if entry.nil? || entry.empty?
        parts = entry.split("\t", 2)
        next unless parts.length == 2
        id = parts[0].to_i
        path_arr = T.let([], T::Array[Integer])
        parts[1].to_s.split(",").each { |seg| path_arr << seg.to_i unless seg.empty? }
        paths[id] = path_arr
      end
      paths
    end

    sig { params(bindings: T::Array[BindingDescriptor], next_id: Integer).returns(Integer) }
    def reassign_binding_ids(bindings, next_id)
      bindings.each do |binding|
        binding.id = next_id
        binding.getter_sym = "__mochi_bind_#{next_id}" unless binding.kind == "each"
        next_id += 1
        binding.branches.each do |branch|
          next_id = reassign_binding_ids(branch.bindings, next_id)
        end
      end
      next_id
    end
  end
end
