# typed: strict

require "cgi"
require "set"
require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/template_expression"
require_relative "../template_elements"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module TimerAdvice
        extend T::Sig

        RULE = T.let("migration/css-timer", String)
        ANIMATION_EVENTS = T.let(Set.new(%w[onanimationend onanimationiteration]).freeze, T::Set[String])
        TIMER_METHODS = T.let(Set.new(%w[after every]).freeze, T::Set[String])
        HIDDEN_CLASSES = T.let(Set.new(%w[hidden sr-only visually-hidden visuallyhidden screen-reader-only offscreen]).freeze, T::Set[String])
        NONVISUAL_MOCHI_METHODS = T.let(Set.new(%w[emit storage_set storage_remove storage_subscribe navigate replace_route]).freeze, T::Set[String])
        NONVISUAL_RECEIVERS = T.let({
          "MochiStore" => Set.new(%w[write clear]).freeze,
          "MochiDownload" => Set.new(%w[save]).freeze,
          "MochiShortcuts" => Set.new(%w[register cancel]).freeze
        }.freeze, T::Hash[String, T::Set[String]])
        MESSAGE = T.let("hidden CSS animation callback '%<handler>s' restarts a driver and repeats nonvisual work; use Mochi.every or Mochi.after with mount-owned cancellation; this is a review prompt, not proof that the loop is incorrect", String)
        SUGGESTION = T.let("Use Mochi.every or Mochi.after with a zero-argument callback and mount-owned cancellation instead of a CSS animation timer; no manual JavaScript is needed.", String)

        class HandlerEvidence
          extend T::Sig
          sig { returns(T::Set[String]) }; attr_reader :mutations, :restarts
          sig { returns(T::Boolean) }; attr_reader :nonvisual_api, :timer_api
          sig { params(mutations: T::Set[String], restarts: T::Set[String], nonvisual_api: T::Boolean, timer_api: T::Boolean).void }
          def initialize(mutations, restarts, nonvisual_api, timer_api)
            @mutations = T.let(mutations, T::Set[String])
            @restarts = T.let(restarts, T::Set[String])
            @nonvisual_api = T.let(nonvisual_api, T::Boolean)
            @timer_api = T.let(timer_api, T::Boolean)
          end
        end

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          severity = config.settings_for(RULE).severity
          return [] unless severity

          output = T.let([], T::Array[Diagnostic])
          files.each do |file|
            source = File.read(file.absolute_path)
            parser = TreeSitter::RubyParser.new
            tree = parser.parse(source)
            root = tree.root_node
            next if root.has_error?

            declarations = TreeSitter::ClassExtractor.extract_class_decls(root)
            groups = T.let({}, T::Hash[String, T::Array[TreeSitter::ClassDecl]])
            declarations.each do |declaration|
              next unless declaration.class?
              (groups[declaration.qualified_name] ||= []) << declaration
            end

            seen = T.let(Set.new, T::Set[[String, String]])
            groups.each_value do |parts|
              next unless parts.any? do |part|
                component = project_index&.class_info(part.qualified_name)
                component ? component.component? : part.component?
              end
              methods = parts.flat_map { |part| direct_methods(part.node) }.sort_by(&:start_byte)
              html_method = methods.reverse.find { |method| method_name(method) == "html" && method.type == "method" }
              next unless html_method
              info = TreeSitter::StringExtractor.template_content_info(html_method)
              next unless info
              content_start = T.cast(info[0], Integer)
              content_finish = T.cast(info[1], Integer)
              raw_template = source.byteslice(content_start, [content_finish - content_start, 0].max).to_s
              decoded = TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
              template = decoded.text
              document = TemplateElements.scan(template)
              css_method = methods.reverse.find { |method| method_name(method) == "css" && method.type == "method" }
              css = if css_method
                      css_info = TreeSitter::StringExtractor.template_content_info(css_method)
                      css_info ? source.byteslice(T.cast(css_info[0], Integer), [T.cast(css_info[1], Integer) - T.cast(css_info[0], Integer), 0].max).to_s : nil
                    end
              expression_parser = TemplateExpressionParser.new
              handler_methods = methods.select { |method| method.type == "method" }.to_h { |method| [T.must(method_name(method)), method] }

              document.elements.each do |element|
                event = animation_event(element)
                next unless event
                handler = event_handler(template, event, expression_parser)
                next unless handler
                next unless hidden_element?(template, element, css, expression_parser)
                method = handler_methods[handler]
                next unless method
                body = method.child_by_field_name("body")
                next unless body

                evidence = handler_evidence(body)
                next if evidence.timer_api
                driver_markup = template.byteslice(element.start, [element.finish - element.start, 0].max).to_s
                driver_state = evidence.restarts.select { |name| driver_markup.include?("@#{name}") }
                next if driver_state.empty?
                repeated_work = evidence.mutations.any? { |name| !driver_state.include?(name) } || evidence.nonvisual_api
                next unless repeated_work

                key = [T.must(parts.last).qualified_name, handler]
                next if seen.include?(key)
                seen << key
                start = content_start + decoded.source_offset(event.name_start)
                finish = content_start + decoded.source_offset(event.name_end)
                output << diagnostic(file, source, start, finish, severity, format(MESSAGE, handler: handler), SUGGESTION)
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(output)
        end

        sig { params(node: TreeSitter::Node).returns(T::Array[TreeSitter::Node]) }
        def self.direct_methods(node)
          result = T.let([], T::Array[TreeSitter::Node])
          body = node.child_by_field_name("body")
          gather_methods(body, result) if body
          result
        end

        sig { params(node: TreeSitter::Node, result: T::Array[TreeSitter::Node]).void }
        def self.gather_methods(node, result)
          node.each_named_child do |child|
            next if %w[class module singleton_class].include?(child.type)
            if %w[method singleton_method].include?(child.type)
              result << child
            else
              gather_methods(child, result)
            end
          end
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(String)) }
        def self.method_name(node)
          node.child_by_field_name(node.type == "command" ? "name" : "name")&.text
        end

        sig { params(element: TemplateElements::Element).returns(T.nilable(TemplateElements::Attribute)) }
        def self.animation_event(element)
          element.attributes.find { |attribute| ANIMATION_EVENTS.include?(T.must(attribute.name.downcase.split(".", 2).first)) }
        end

        sig { params(template: String, attribute: TemplateElements::Attribute, parser: TemplateExpressionParser).returns(T.nilable(String)) }
        def self.event_handler(template, attribute, parser)
          value = attribute_value(template, attribute).strip
          return nil if value.empty?
          expressions = parser.scan(value, "event", validate: false)
          return nil unless expressions.length == 1
          expression = T.must(expressions.first)
          return nil unless expression.full_text(value) == value
          method, = parser.parse_call(expression.source)
          method = method.delete_prefix("self.") if method.start_with?("self.")
          method if simple_method?(method)
        rescue TemplateExpressionError
          nil
        end

        sig { params(name: String).returns(T::Boolean) }
        def self.simple_method?(name)
          !name.empty? && /\A[a-z_][a-zA-Z0-9_]*[!?=]?\z/.match?(name)
        end

        sig { params(template: String, element: TemplateElements::Element, css: T.nilable(String), parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.hidden_element?(template, element, css, parser)
          current = T.let(element, T.nilable(TemplateElements::Element))
          while current
            return true if hidden_element_itself?(template, current, css, parser)
            current = current.parent
          end
          false
        end

        sig { params(template: String, element: TemplateElements::Element, css: T.nilable(String), parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.hidden_element_itself?(template, element, css, parser)
          return true if hidden_boolean_attribute?(template, element, "hidden", parser)
          return true if aria_hidden?(template, element, parser)
          return true if hidden_boolean_attribute?(template, element, "inert", parser)
          if style = element.attribute("style")
            return true if hidden_declarations?(attribute_value(template, style))
          end
          if classes = element.attribute("class")
            class_tokens(attribute_value(template, classes)).each do |token|
              return true if hidden_class_name?(token)
              return true if css && css_hides_class?(css, token)
            end
          end
          false
        end

        sig { params(template: String, element: TemplateElements::Element, name: String, parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.hidden_boolean_attribute?(template, element, name, parser)
          attribute = element.attribute(name)
          return false unless attribute
          return true if attribute.bare
          value = attribute_value(template, attribute).strip
          return false if dynamic_value?(value, parser)
          value.downcase != "false"
        end

        sig { params(template: String, element: TemplateElements::Element, parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.aria_hidden?(template, element, parser)
          attribute = element.attribute("aria-hidden")
          return false unless attribute && !attribute.bare
          value = attribute_value(template, attribute).strip
          return false if dynamic_value?(value, parser)
          value.downcase == "true"
        end

        sig { params(value: String, parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.dynamic_value?(value, parser)
          !parser.scan(value, "attribute", validate: false).empty?
        rescue TemplateExpressionError
          true
        end

        sig { params(template: String, attribute: TemplateElements::Attribute).returns(String) }
        def self.attribute_value(template, attribute)
          CGI.unescapeHTML(template.byteslice(attribute.value_start, [attribute.value_end - attribute.value_start, 0].max).to_s)
        end

        sig { params(value: String).returns(T::Array[String]) }
        def self.class_tokens(value)
          value.split(/\s+/).reject(&:empty?).reject { |token| token.include?("{") || token.include?("}") }.map(&:downcase)
        end

        sig { params(token: String).returns(T::Boolean) }
        def self.hidden_class_name?(token)
          HIDDEN_CLASSES.include?(token) || token.start_with?("hidden-") || token.end_with?("-hidden") || token.include?("visually-hidden") || token.include?("screen-reader-only")
        end

        sig { params(text: String).returns(T::Boolean) }
        def self.hidden_declarations?(text)
          text.split(";").each do |declaration|
            name, separator, value = declaration.partition(":")
            next if separator.empty?
            property = name.strip.downcase
            literal = value.strip.downcase
            next if literal.empty?
            case property
            when "visibility" then return true if literal == "hidden"
            when "opacity" then return true if /\A0(?:\.0+)?\z/.match?(literal)
            when "width", "height" then return true if %w[0 0px 1px].include?(literal)
            when "overflow" then return true if literal == "hidden"
            when "display" then return true if literal == "none"
            when "font-size" then return true if %w[0 0px].include?(literal)
            when "clip", "clip-path" then return true
            when "transform" then return true if literal.gsub(/\s+/, "").start_with?("scale(0")
            when "left", "top" then return true if literal.start_with?("-")
            end
          end
          false
        end

        sig { params(css: String, token: String).returns(T::Boolean) }
        def self.css_hides_class?(css, token)
          needle = ".#{token}".b
          source = css.b
          search = 0
          while (index = source.index(needle, search))
            after = index + needle.bytesize
            byte = after < source.bytesize ? source.getbyte(after) : nil
            boundary = byte.nil? || !class_name_byte?(byte)
            if boundary
              if brace = source.index("{".b, after)
                if closing = source.index("}".b, brace + 1)
                  return true if hidden_declarations?(source.byteslice(brace + 1, [closing - (brace + 1), 0].max).to_s)
                end
              end
            end
            search = index + 1
          end
          false
        end

        sig { params(byte: Integer).returns(T::Boolean) }
        def self.class_name_byte?(byte)
          (48..57).cover?(byte) || (65..90).cover?(byte) || (97..122).cover?(byte) || byte == 95 || byte == 45
        end

        sig { params(body: TreeSitter::Node).returns(HandlerEvidence) }
        def self.handler_evidence(body)
          mutations = T.let(Set.new, T::Set[String])
          restarts = T.let(Set.new, T::Set[String])
          mutation_counts = T.let({}, T::Hash[String, Integer])
          nonvisual_api = T.let(false, T::Boolean)
          timer_api = T.let(false, T::Boolean)
          visit_handler(body) do |node|
            case node.type
            when "assignment", "operator_assignment", "multiple_assignment"
              if left = node.child_by_field_name("left")
                names = mutation_names(left)
                names.each do |name|
                  mutations << name
                  mutation_counts[name] = mutation_counts.fetch(name, 0) + 1
                end
                if node.type == "operator_assignment"
                  names.each { |name| restarts << name }
                elsif right = node.child_by_field_name("right")
                  mentioned = instance_variables(right)
                  names.each { |name| restarts << name if mentioned.include?(name) }
                end
              end
            when "binary"
              left = node.child_by_field_name("left")
              operator = node.child(1)
              if left && operator.text == "<<"
                mutation_names(left).each do |name|
                  mutations << name
                  mutation_counts[name] = mutation_counts.fetch(name, 0) + 1
                  restarts << name
                end
              end
            when "call", "command"
              method = node.child_by_field_name(node.type == "command" ? "name" : "method")
              receiver = node.child_by_field_name("receiver")
              if method && receiver && receiver.text == "Mochi" && TIMER_METHODS.include?(method.text)
                timer_api = true
              elsif nonvisual_call?(method&.text, receiver&.text)
                nonvisual_api = true
              end
            end
          end
          mutation_counts.each { |name, count| restarts << name if count > 1 }
          HandlerEvidence.new(mutations, restarts, nonvisual_api, timer_api)
        end

        sig { params(node: TreeSitter::Node, block: T.proc.params(node: TreeSitter::Node).void).void }
        def self.visit_handler(node, &block)
          stack = T.let([node], T::Array[TreeSitter::Node])
          until stack.empty?
            current = T.must(stack.pop)
            next if %w[method singleton_method class module singleton_class].include?(current.type)
            yield current
            children = T.let([], T::Array[TreeSitter::Node])
            current.each_named_child { |child| children << child }
            children.reverse_each { |child| stack.push(child) }
          end
        end

        sig { params(node: TreeSitter::Node).returns(T::Array[String]) }
        def self.mutation_names(node)
          names = T.let([], T::Array[String])
          collect_mutations(node, names)
          names
        end

        sig { params(node: TreeSitter::Node, names: T::Array[String]).void }
        def self.collect_mutations(node, names)
          case node.type
          when "instance_variable"
            names << node.text.delete_prefix("@")
          when "element_reference"
            collect_mutations(node.named_child(0), names) if node.named_child_count.positive?
          when "left_assignment_list", "destructured_left_assignment", "rest_assignment"
            node.each_named_child { |child| collect_mutations(child, names) }
          end
        end

        sig { params(node: TreeSitter::Node).returns(T::Set[String]) }
        def self.instance_variables(node)
          names = T.let(Set.new, T::Set[String])
          visit_instance_variables(node, names)
          names
        end

        sig { params(node: TreeSitter::Node, names: T::Set[String]).void }
        def self.visit_instance_variables(node, names)
          names << node.text.delete_prefix("@") if node.type == "instance_variable"
          node.each_named_child { |child| visit_instance_variables(child, names) }
        end

        sig { params(method: T.nilable(String), receiver: T.nilable(String)).returns(T::Boolean) }
        def self.nonvisual_call?(method, receiver)
          return false unless method
          if receiver == "Mochi"
            return NONVISUAL_MOCHI_METHODS.include?(method)
          elsif receiver
            known = NONVISUAL_RECEIVERS[receiver]
            return known.include?(method) if known
            return method == "emit" if receiver == "self"
            return false
          end
          method == "emit"
        end

        sig { params(file: SourceFile, source: String, start_byte: Integer, end_byte: Integer, severity: Severity, message: String, suggestion: String).returns(Diagnostic) }
        def self.diagnostic(file, source, start_byte, end_byte, severity, message, suggestion)
          start_line, start_column = position(source, start_byte)
          end_line, end_column = position(source, end_byte)
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column,
            end_line: end_line, end_column: end_column, start_byte: start_byte, end_byte: end_byte,
            severity: severity, rule: RULE, message: message, suggestion: suggestion)
        end

        sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
        def self.position(source, offset)
          prefix = source.byteslice(0, [offset, 0].max).to_s
          [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
        end
      end
    end
  end
end
