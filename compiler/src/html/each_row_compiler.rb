# typed: true

require "sorbet-runtime"
require "json"
require_relative "html_dom"
require_relative "each_processor"
require_relative "each_row_template"
require_relative "attribute_conditional_extractor"
require_relative "attribute_hash_extractor"
require_relative "conditional_processor"
require_relative "event_argument"
require_relative "event_action"
require_relative "event_argument_extractor"
require_relative "html_attributes"

module Mochi
  class EachRowCompiler
    extend T::Sig
    SENTINEL_START = "\uE002"
    SENTINEL_END = "\uE003"

    sig { params(block: EachBlock, parser: TemplateExpressionParser, context: EachRowDomContext, ids: EachRowIds).returns(EachRowTemplate) }
    def self.compile(block, parser, context = EachRowDomContext.new, ids = EachRowIds.new(block.id + 1))
      compile_row(block, parser, [], context, ids)
    end

    sig { params(block: EachBlock, parser: TemplateExpressionParser, parent_scope: T::Array[EachRowScope], context: EachRowDomContext, ids: EachRowIds).returns(EachRowTemplate) }
    def self.compile_row(block, parser, parent_scope, context, ids)
      item_name = block.loop_def.item_name
      declared_index = block.loop_def.index_name
      index_name = declared_index || "index"
      if item_name == index_name
        raise TemplateExpressionError, "each item and index must have different names, got #{item_name.inspect}"
      end
      parser.validate_source!(block.loop_def.array_name, "each")
      key_expression = block.loop_def.key_expression
      parser.validate_source!(key_expression, "each key") if key_expression
      scope = T.let([], T::Array[EachRowScope])
      parent_scope.each { |entry| scope << entry }
      scope << EachRowScope.new(item_name: item_name, index_name: index_name, declared_index: declared_index)
      row_span = parser.locator&.locate_row(block.loop_def.array_name)
      fragment = compile_fragment(block.content, block.id, parser, scope, context, ids, row_span)
      EachRowTemplate.new(
        block_id: block.id,
        items_expression: block.loop_def.array_name,
        item_name: item_name,
        index_name: index_name,
        declared_index: declared_index,
        template: fragment.template,
        bindings: fragment.bindings,
        events: fragment.events,
        children: fragment.children,
        scope: scope,
        key_expression: key_expression,
        span: row_span,
        attribute_conditionals: fragment.attribute_conditionals,
        attribute_hashes: fragment.attribute_hashes,
        context_tag: context.tag,
        context_namespace: context.namespace,
        conditionals: fragment.conditionals
      )
    end

    sig { params(template: String, fragment_id: Integer, parser: TemplateExpressionParser, scope: T::Array[EachRowScope], context: EachRowDomContext, ids: EachRowIds, row_span: T.untyped).returns(EachRowFragment) }
    def self.compile_fragment(template, fragment_id, parser, scope, context, ids, row_span = nil)
      # The component pass shields doubled braces before it discovers row
      # blocks. Restore them here so row-scoped attribute helpers can inspect
      # hash literals, then escape literal braces again after those helpers run.
      template = template.gsub("\uE000", "{{").gsub("\uE001", "}}")
      scope_names = scope.flat_map { |entry| [entry.item_name, entry.index_name, "index"] }.uniq
      if (with_directive = /\{with(?:\s|})/.match(template))
        raise TemplateExpressionError.new("the {with} directive is not supported; move the lookup into a Ruby helper method and call that method in the template", parser.locator&.locate(T.must(with_directive[0])))
      end

      hash_result = AttributeHashExtractor.process(template, parser)
      conditional_attribute_result = AttributeConditionalExtractor.process(hash_result.html, parser)
      scope_arguments = scope.flat_map { |entry| [entry.item_name, entry.index_name] }.join(", ")
      template = conditional_attribute_result.html
        .gsub(/\{__mochi_attr_cond_(\d+)\}/) { "{__mochi_each_#{fragment_id}_attr_cond_#{$1}(#{scope_arguments})}" }
        .gsub(/\{__mochi_attr_hash_(\d+)\}/) { "{__mochi_each_#{fragment_id}_attr_hash_#{$1}(#{scope_arguments})}" }
      template = TemplateExpressionParser.escape_literal_braces(template)
      conditional_result = ConditionalProcessor.process(template)
      conditional_blocks = conditional_result.conditionals.reject do |block|
        conditional_result.conditionals.any? { |other| !other.equal?(block) && other.contains?(block) }
      end.sort_by(&:start_pos)
      condition_ids = {}
      conditional_blocks.each { |block| condition_ids[block.id] = ids.take }
      compiled_template = conditional_result.html.gsub(/<!--if-anchor-(\d+)-->/) do
        "<!--mochi-cond-#{condition_ids[$1.to_i]}-->"
      end

      each_result = EachProcessor.process(compiled_template, ids.next_id)
      ids.next_id += each_result.each_blocks.length
      children_blocks = EachProcessor.roots(each_result.each_blocks)
      compiled_template = each_result.html.gsub("<!--each-anchor-", "<!--mochi-each-")
      child_contexts = children_blocks.to_h { |child| [child.id, context_for_marker(compiled_template, "mochi-each-#{child.id}", context, parser)] }

      compiled_template, bound_actions = extract_bound_actions(compiled_template, parser)
      events = T.let([], T::Array[EachRowEventDescriptor])
      event_index = 0
      compiled_template, = EventArgumentExtractor.rewrite(compiled_template) do |call|
        args = call.arguments.map { |argument| EventArgumentDescriptor.parse(argument) }
        handler = call.method_name
        actions = T.let([], T::Array[EventAction])
        if marker = /\A__mochi_bound_(\d+)__(.*)\z/m.match(handler)
          handler = T.must(marker[2])
          actions = bound_actions[T.must(marker[1]).to_i]&.dup || []
        end
        actions << EventAction.new(kind: "call", target: handler, args: args) unless actions.empty? || handler.empty?
        if args.any? { |argument| argument.kind == "element" }
          raise TemplateExpressionError, "DOM elements cannot be passed to Ruby event handlers; use $event"
        end
        wrapper = handler
        unless args.empty? && actions.empty?
          event_index += 1
          wrapper = "__mochi_each_#{fragment_id}_ev_#{event_index}"
        end
        events << EachRowEventDescriptor.new(event: call.event, handler: handler, wrapper_sym: wrapper, args: args, scope: scope.dup, span: call.span, component: call.component?, modifiers: call.modifiers, actions: actions)
        result = %(data-mochi-#{call.event}="#{wrapper}")
        result += %( data-mochi-modifiers-#{call.event}="#{call.modifiers.join(",")}") unless call.modifiers.empty?
        result
      end

      expressions = parser.scan(compiled_template, "each", scope_names, validate: true)
      expressions.each do |expression|
        inner = expression.source
        if inner == "else" || inner == "end" || ["if ", "unless ", "elsif ", "each "].any? { |prefix| inner.start_with?(prefix) }
          raise TemplateExpressionError.new("template block '#{inner}' was not compiled inside an each row", expression.span)
        end
      end

      replacements = expressions.each_with_index.map do |expression, slot|
        [expression.template_start, expression.template_end, sentinel(slot)]
      end
      replacements.sort_by { |start, _finish, _token| -start }.each do |start, finish, token|
        compiled_template = compiled_template.byteslice(0, [start, 0].max).to_s + token + compiled_template.byteslice(finish, [compiled_template.bytesize - finish, 0].max).to_s
      end

      validate_context_nesting(parser.html_safe(compiled_template), context, row_span)
      classification = classify_slots(compiled_template, context)
      bindings = expressions.each_with_index.map do |expression, slot|
        kind, attr_name = classification[slot] || raise(TemplateExpressionError.new("each row expression was lost while parsing", expression.span))
        trusted = TemplateExpressionParser.trusted_markup_source(expression.source)
        if trusted && kind == "attr"
          raise TemplateExpressionError.new("Mochi.raw is only supported in text content, not in the #{attr_name} attribute", expression.span)
        end
        EachRowBindingDescriptor.new(slot: slot, kind: trusted ? "html" : kind, attr_name: attr_name, expression: trusted || expression.source, span: expression.span, trusted_markup: !trusted.nil?, attr_kind: kind == "attr" && attr_name ? HtmlAttributes.kind(attr_name) : nil)
      end

      children = children_blocks.map { |child| compile_row(child, parser, scope, T.must(child_contexts[child.id]), ids) }
      conditionals = conditional_blocks.map do |block|
        branch_context = context_for_marker(compiled_template, "mochi-cond-#{T.must(condition_ids[block.id])}", context, parser)
        block.branches.each { |branch| parser.validate_source!(branch.condition, "row condition") if branch.condition }
        branches = block.branches.map do |branch|
          branch_id = ids.take
          branch_span = parser.locator&.locate_branch(branch.condition || branch.content)
          compile_fragment(branch.content, branch_id, parser, scope, branch_context, ids, branch_span)
        end
        EachRowConditional.new(id: condition_ids.fetch(block.id), conditions: block.branches.map(&:condition), branches: branches, span: parser.locator&.locate(block.condition || ""))
      end
      marker_replacements = TemplateAttributes.scan(compiled_template).each_with_object({}) do |attribute, result|
        result[attribute.start] = "" if attribute.name.start_with?("data-mochi-bind-")
      end
      compiled_template = TemplateAttributes.rewrite(compiled_template, marker_replacements)
      EachRowFragment.new(block_id: fragment_id, template: inert_svg_attributes(compiled_template, context), bindings: bindings, events: events, children: children, scope: scope, span: row_span, attribute_conditionals: conditional_attribute_result.conditionals, attribute_hashes: hash_result.hashes, context_tag: context.tag, context_namespace: context.namespace, conditionals: conditionals)
    end

    sig { params(template: String, parser: TemplateExpressionParser).returns([String, T::Hash[Integer, T::Array[EventAction]]]) }
    def self.extract_bound_actions(template, parser)
      actions = T.let({}, T::Hash[Integer, T::Array[EventAction]])
      replacements = T.let({}, T::Hash[Integer, String])
      TemplateAttributes.scan(template).group_by(&:element_start).each_value do |attributes|
        bindings = attributes.select { |attribute| %w[bind:value bind:checked].include?(attribute.name) }
        bindings.group_by { |attribute| BoundProperty.event(T.must(attribute.name[5..]), attribute.tag) }.each do |event, group|
          marker = actions.length
          actions[marker] = group.map do |attribute|
            property = T.must(attribute.name[5..])
            expression = BoundProperty.expression(attribute.value(template), property, parser)
            replacements[attribute.start] = %(#{property}="{#{expression.source}}" data-mochi-bind-#{property}="")
            EventAction.new(kind: "set", target: expression.source, property: property, span: expression.span)
          end
          explicit = attributes.find do |attribute|
            EventArgumentExtractor::EVENT_NAME.match?(attribute.name) &&
              !attribute.name.start_with?("on:") && EventCall.new(attribute.name, "", []).event == event
          end
          if explicit
            value = explicit.value(template).strip
            handler = value.delete_prefix("{").delete_suffix("}")
            replacements[explicit.start] = %(#{explicit.name}="{__mochi_bound_#{marker}__#{handler}}")
          else
            first = T.must(group.first)
            replacements[first.start] = T.must(replacements[first.start]) + %( on#{event}="{__mochi_bound_#{marker}__}")
          end
        end
      end
      [TemplateAttributes.rewrite(template, replacements), actions]
    end

    sig { params(slot: Integer).returns(String) }
    def self.sentinel(slot) = "#{SENTINEL_START}#{slot}#{SENTINEL_END}"

    sig { params(template: String, context: EachRowDomContext).returns(T::Hash[Integer, [String, T.nilable(String)]]) }
    def self.classify_slots(template, context)
      return {} unless template.include?(SENTINEL_START)
      if RUBY_ENGINE == "spinel"
        ctx_tag = context.tag
        ctx_ns = context.namespace
        raw = GooseHtmlBridge.mochi_goose_html_classify_slots(template, template.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize)
        result = T.let({}, T::Hash[Integer, [String, T.nilable(String)]])
        return result if raw.empty?
        lines = raw.split("\n")
        idx = 0
        while idx < lines.length
          entry = lines[idx]
          idx += 1
          next if entry.nil? || entry.empty?
          parts = entry.split("\t", 3)
          next unless parts.length == 3
          slot = parts[0].to_i
          kind = parts[1].to_s
          attr_raw = parts[2].to_s
          attr_name = attr_raw.empty? ? nil : attr_raw
          result[slot] = [kind, attr_name]
        end
        return result
      end
      result = {}
      wrapped = wrap_in_context(template, context)
      body = HtmlDom.parse(wrapped).css("body").first
      walk_classify(body, result) if body
      result
    end

    sig { params(template: String, context: EachRowDomContext).returns(String) }
    def self.wrap_in_context(template, context)
      tag = context.tag.downcase
      return tag == "svg" ? "<svg>#{template}</svg>" : "<svg><#{tag}>#{template}</#{tag}></svg>" if context.namespace == "svg"
      case tag
      when "table" then "<table>#{template}</table>"
      when "tbody", "thead", "tfoot" then "<table><#{tag}>#{template}</#{tag}></table>"
      when "tr" then "<table><tbody><tr>#{template}</tr></tbody></table>"
      when "td", "th" then "<table><tbody><tr><#{tag}>#{template}</#{tag}></tr></tbody></table>"
      when "select" then "<select>#{template}</select>"
      when "option" then "<select><option>#{template}</option></select>"
      else "<#{tag}>#{template}</#{tag}>"
      end
    end

    sig { params(template: String, context: EachRowDomContext, span: T.untyped).void }
    def self.validate_context_nesting(template, context, span)
      return if context.namespace == "svg"
      parent = context.tag.downcase
      allowed = case parent
                when "table" then %w[caption colgroup thead tbody tfoot tr style script template]
                when "tbody", "thead", "tfoot" then %w[tr style script template]
                when "tr" then %w[td th style script template]
                when "select" then %w[option optgroup hr script template]
                when "optgroup" then %w[option script template]
                when "colgroup" then %w[col template]
                else return
                end
      root_tags(template).each do |tag|
        invalid = case tag
                  when "tr" then !%w[table tbody thead tfoot].include?(parent)
                  when "td", "th" then parent != "tr"
                  when "tbody", "thead", "tfoot", "caption", "colgroup" then parent != "table"
                  when "col" then parent != "colgroup"
                  when "option", "optgroup" then !%w[select optgroup].include?(parent)
                  else false
                  end
        if invalid || !allowed.include?(tag)
          raise TemplateExpressionError.new("<#{tag}> cannot be a row root inside <#{context.tag}>; use valid HTML nesting for this row", span)
        end
      end
    end

    sig { params(template: String).returns(T::Array[String]) }
    def self.root_tags(template)
      tags = []
      depth = 0
      template.scan(/<\/?[a-zA-Z][a-zA-Z0-9:-]*\b[^>]*>/) do |matched|
        token = T.cast(matched, String)
        name_start = token.start_with?("</") ? 2 : 1
        name_end = name_start
        while name_end < token.length
          ch = token[name_end]
          break unless ch && ((ch >= "A" && ch <= "Z") || (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == ":" || ch == "-")
          name_end += 1
        end
        name = T.must(token[name_start...name_end]).downcase
        if token.start_with?("</")
          depth -= 1 if depth.positive?
        else
          tags << name if depth.zero?
          depth += 1 unless token.end_with?("/>") || %w[area base br col embed hr img input link meta param source track wbr].include?(name)
        end
      end
      tags
    end

    sig { params(template: String, marker: String, context: EachRowDomContext, parser: TemplateExpressionParser).returns(EachRowDomContext) }
    def self.context_for_marker(template, marker, context, parser = TemplateExpressionParser.new)
      safe = parser.html_safe(template)
      marker_tag = "mochi-template-#{marker}"
      if RUBY_ENGINE == "spinel"
        ctx_tag = context.tag
        ctx_ns = context.namespace
        found = GooseHtmlBridge.mochi_goose_html_context_for_marker(safe, safe.bytesize, marker, marker.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize)
        if found.empty?
          safe2 = safe.gsub("<!--#{marker}-->", "<#{marker_tag}></#{marker_tag}>")
          found = GooseHtmlBridge.mochi_goose_html_context_for_marker(safe2, safe2.bytesize, marker, marker.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize)
        end
        return context if found.empty?
        parts = found.split("\t", 2)
        return EachRowDomContext.new(tag: parts[0].to_s, namespace: parts[1].to_s)
      end
      body = HtmlDom.parse(wrap_in_context(safe, context)).css("body").first
      anchor = find_marker(body, marker, marker_tag) if body
      unless anchor
        safe = safe.gsub("<!--#{marker}-->", "<#{marker_tag}></#{marker_tag}>")
        body = HtmlDom.parse(wrap_in_context(safe, context)).css("body").first
        anchor = find_marker(body, marker, marker_tag) if body
      end
      parent = anchor&.parent
      return context unless parent
      namespace = context.namespace
      ancestors = []
      node = T.let(parent, T.nilable(HtmlDom::Node))
      while node
        ancestors << node
        node = node.parent
      end
      ancestors.reverse_each do |ancestor|
        namespace = "svg" if ancestor.name.downcase == "svg"
        namespace = "html" if ancestor.name.downcase == "foreignobject"
      end
      EachRowDomContext.new(tag: parent.name, namespace: namespace)
    end

    sig { params(node: HtmlDom::Node, marker: String, marker_tag: String).returns(T.nilable(HtmlDom::Node)) }
    def self.find_marker(node, marker, marker_tag)
      return node if node.name == marker_tag
      return node if node.comment? && node.text == marker
      node.children.each do |child|
        found = find_marker(child, marker, marker_tag)
        return found if found
      end
      nil
    end

    sig { params(node: HtmlDom::Node, marker: String).returns(T.nilable(HtmlDom::Node)) }
    def self.find_comment(node, marker)
      return node if node.comment? && node.text == marker
      node.children.each do |child|
        found = find_comment(child, marker)
        return found if found
      end
      nil
    end

    sig { params(template: String, context: EachRowDomContext).returns(String) }
    def self.inert_svg_attributes(template, context)
      return template unless template.include?(SENTINEL_START)
      return template unless context.namespace == "svg" || template.include?("<svg") || template.include?("<SVG")
      if RUBY_ENGINE == "spinel"
        ctx_tag = context.tag
        ctx_ns = context.namespace
        return GooseHtmlBridge.mochi_goose_html_defer_row_svg(template, template.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize)
      end
      root = fragment_root(template, context)
      return template unless root
      changed = defer_svg_attributes(root, context.namespace)
      changed ? root.inner_html : template
    end

    sig { params(template: String, context: EachRowDomContext).returns(T.nilable(HtmlDom::Node)) }
    def self.fragment_root(template, context)
      body = HtmlDom.parse(wrap_in_context(template, context)).css("body").first
      return body if context.tag == "body"
      body&.css(context.tag)&.first
    end

    sig { params(node: HtmlDom::Node, namespace: String).returns(T::Boolean) }
    def self.defer_svg_attributes(node, namespace)
      tag = node.name.downcase
      namespace = "svg" if tag == "svg"
      changed = T.let(false, T::Boolean)
      if namespace == "svg"
        node.attributes.to_a.each_with_index do |(name, attribute), index|
          value = attribute.value
          next unless value.include?(SENTINEL_START)
          node.remove_attribute(name)
          node["data-mochi-row-attr-#{index}"] = JSON.generate({"name" => name, "template" => value})
          changed = true
        end
      end
      namespace = "html" if tag == "foreignobject"
      node.children.each { |child| changed = defer_svg_attributes(child, namespace) || changed }
      changed
    end


    sig { params(node: HtmlDom::Node, result: T::Hash[Integer, [String, T.nilable(String)]]).void }
    def self.walk_classify(node, result)
      if node.name == "#text"
        slots_in(node.text).each { |slot| result[slot] = ["text", nil] }
        return
      end
      node.attributes.each do |name, attribute|
        kind = node.attributes.key?("data-mochi-bind-#{name}") ? "prop" : "attr"
        slots_in(attribute.value).each { |slot| result[slot] = [kind, name] }
      end
      node.children.each { |child| walk_classify(child, result) }
    end

    sig { params(text: String).returns(T::Array[Integer]) }
    def self.slots_in(text)
      slots = T.let([], T::Array[Integer])
      cursor = 0
      while (start_idx = text.index(SENTINEL_START, cursor))
        num_start = start_idx + SENTINEL_START.length
        end_idx = text.index(SENTINEL_END, num_start)
        break unless end_idx

        raw = text[num_start...end_idx].to_s
        if !raw.empty? && /\A[0-9]+\z/.match?(raw)
          slots << raw.to_i
          cursor = end_idx + SENTINEL_END.length
        else
          cursor = num_start
        end
      end
      slots
    end
  end
end
