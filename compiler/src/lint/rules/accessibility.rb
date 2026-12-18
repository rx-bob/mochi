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
      module Accessibility
        extend T::Sig
        CONTROL_NAME = T.let("accessibility/control-name", String)
        KEYBOARD_ACTIVATION = T.let("accessibility/keyboard-activation", String)
        HTML_TAGS = T.let(Set.new(%w[a abbr address area article aside audio b base bdi bdo blockquote body br button canvas caption cite code col colgroup data datalist dd del details dfn dialog div dl dt em embed fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 head header hgroup hr html i iframe img input ins kbd label legend li link main map mark menu meta meter nav noscript object ol optgroup option output p param picture pre progress q rp rt ruby s samp script section select slot small source span strong style sub summary sup table tbody td template textarea tfoot th thead time title tr track u ul var video wbr]).freeze, T::Set[String])
        NON_CONTENT_TAGS = T.let(Set.new(%w[area base br canvas embed hr iframe input link meta object param picture script select source style template textarea title track video audio wbr]).freeze, T::Set[String])
        NATIVE_FORM_TAGS = T.let(Set.new(%w[button input select textarea]).freeze, T::Set[String])
        INERT_TAGS = T.let(Set.new(%w[clippath defs filter lineargradient marker mask pattern radialgradient script style symbol template]).freeze, T::Set[String])

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          control_severity = config.settings_for(CONTROL_NAME).severity
          keyboard_severity = config.settings_for(KEYBOARD_ACTIVATION).severity
          return [] unless control_severity || keyboard_severity
          result = T.let([], T::Array[Diagnostic])
          files.each do |file|
            source = File.read(file.absolute_path)
            parser = TreeSitter::RubyParser.new
            tree = parser.parse(source)
            TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
              next unless decl.class?
              component = project_index&.class_info(decl.qualified_name)
              next unless component ? component.component? : decl.component?
              method = direct_html(decl.node)
              next unless method
              info = TreeSitter::StringExtractor.template_content_info(method)
              next unless info
              start = T.cast(info[0], Integer)
              raw_template = source.byteslice(start, [T.cast(info[1], Integer) - start, 0].max).to_s
              decoded = TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
              audit = Audit.new(file, source, decoded, start)
              result.concat(audit.control_issues(control_severity)) if control_severity
              result.concat(audit.keyboard_issues(keyboard_severity)) if keyboard_severity
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(result)
        end

        class Audit
          extend T::Sig
          sig { params(file: SourceFile, source: String, decoded: DecodedTemplate, source_start: Integer).void }
          def initialize(file, source, decoded, source_start)
            @file = T.let(file, SourceFile)
            @source = T.let(source, String)
            @template = T.let(decoded.text, String)
            @decoded = T.let(decoded, DecodedTemplate)
            @source_start = T.let(source_start, Integer)
            @parser = T.let(TemplateExpressionParser.new, TemplateExpressionParser)
            @document = T.let(TemplateElements.scan(@template, @parser), TemplateElements::Document)
            @ids = T.let({}, T::Hash[String, TemplateElements::Element])
            @visibility_cache = T.let({}, T::Hash[TemplateElements::Element, Symbol])
            @document.elements.each do |element|
              attribute = element.attribute("id")
              next unless attribute && !attribute.bare
              value = attribute_text(attribute)
              next if dynamic?(value)
              id = value.strip
              @ids[id] ||= element unless id.empty?
            end
          end

          sig { params(severity: Severity).returns(T::Array[Diagnostic]) }
          def control_issues(severity)
            @document.elements.filter_map do |element|
              next unless control_applicable?(element) && !inert?(element)
              next unless visibility(element) == :visible && name_status(element) == :empty
              issue(element, severity, CONTROL_NAME, "#{control_description(element)} has no accessible name", "add visible text, aria-label, aria-labelledby, or an image alt value")
            end
          end

          sig { params(severity: Severity).returns(T::Array[Diagnostic]) }
          def keyboard_issues(severity)
            @document.elements.filter_map do |element|
              next unless role_button?(element) && !native_interactive?(element) && !inert?(element)
              next unless click_handler?(element) && !key_handler?(element) && visibility(element) == :visible
              next if element.dynamic_attributes
              issue(element, severity, KEYBOARD_ACTIVATION, "<#{element.tag} role=\"button\"> handles onclick but has no local onkeydown or onkeyup handler", "use a native <button> or add onkeydown/onkeyup on the same element")
            end
          end

          private
          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def control_applicable?(element)
            return true if element.tag == "button"
            return true if element.tag == "a" && element.attribute("href")
            return false if NATIVE_FORM_TAGS.include?(element.tag)
            role_button?(element)
          end

          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def inert?(element)
            current = T.let(element, T.nilable(TemplateElements::Element))
            while current
              return true if INERT_TAGS.include?(current.tag)
              current = current.parent
            end
            false
          end

          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def native_interactive?(element)
            return true if %w[button input select textarea summary].include?(element.tag)
            element.tag == "a" && !element.attribute("href").nil?
          end

          sig { params(element: TemplateElements::Element).returns(String) }
          def control_description(element)
            return "<button>" if element.tag == "button"
            return "<a href>" if element.tag == "a" && element.attribute("href")
            "<#{element.tag} role=\"button\">"
          end

          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def role_button?(element)
            role = element.attribute("role")
            return false unless role && !role.bare
            value = attribute_text(role)
            !dynamic?(value) && value.downcase.split.include?("button")
          end

          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def click_handler?(element) = element.attributes.any? { |attribute| event_attribute?(attribute.name, "onclick") }
          sig { params(element: TemplateElements::Element).returns(T::Boolean) }
          def key_handler?(element) = element.attributes.any? { |attribute| event_attribute?(attribute.name, "onkeydown") || event_attribute?(attribute.name, "onkeyup") }
          sig { params(name: String, event: String).returns(T::Boolean) }
          def event_attribute?(name, event)
            normalized = name.downcase
            normalized == event || normalized.start_with?("#{event}.")
          end

          sig { params(element: TemplateElements::Element, visited: T::Set[TemplateElements::Element], ignore_visibility: T::Boolean).returns(Symbol) }
          def name_status(element, visited = Set.new, ignore_visibility: false)
            unless ignore_visibility
              state = visibility(element)
              return :empty if state == :hidden
              return :unknown if state == :unknown
            end
            return :unknown if visited.include?(element)
            next_visited = visited.dup.add(element)
            if (label = element.attribute("aria-label"))
              return :unknown if label.bare
              value = attribute_text(label)
              return :unknown if dynamic?(value)
              return :named unless value.strip.empty?
            end
            if (labelled = element.attribute("aria-labelledby"))
              return :unknown if labelled.bare
              value = attribute_text(labelled)
              return :unknown if dynamic?(value)
              unresolved = T.let(false, T::Boolean)
              value.split.each do |id|
                target = @ids[id]
                if target
                  state = name_status(target, next_visited, ignore_visibility: true)
                  return :named if state == :named
                  unresolved = true if state == :unknown
                else
                  unresolved = true
                end
              end
              return :unknown if unresolved
            end
            return image_status(element) if element.tag == "img"
            return svg_status(element, next_visited) if element.tag == "svg"
            named = T.let(false, T::Boolean)
            unknown = T.let(element.dynamic_content, T::Boolean)
            element.text_segments.each { |segment| named = true unless text_value(segment).strip.empty? }
            element.children.each do |child|
              state = child_status(child, next_visited)
              named = true if state == :named
              unknown = true if state == :unknown
            end
            return :named if named
            return :unknown if unknown || element.dynamic_attributes
            :empty
          end

          sig { params(element: TemplateElements::Element, visited: T::Set[TemplateElements::Element]).returns(Symbol) }
          def svg_status(element, visited)
            title = element.children.find { |child| child.tag == "title" }
            title ? title_status(title) : :empty
          end

          sig { params(element: TemplateElements::Element).returns(Symbol) }
          def title_status(element)
            return :unknown if element.dynamic_content
            element.text_segments.each { |segment| return :named unless text_value(segment).strip.empty? }
            element.children.any? { |child| child.tag != "br" } ? :unknown : :empty
          end

          sig { params(element: TemplateElements::Element, visited: T::Set[TemplateElements::Element]).returns(Symbol) }
          def child_status(element, visited)
            state = visibility(element)
            return :empty if state == :hidden
            return :unknown if state == :unknown
            return image_status(element) if element.tag == "img"
            return name_status(element, visited) if element.tag == "svg"
            return :unknown if element.tag == "slot"
            return :unknown if element.tag.include?("-") || !HTML_TAGS.include?(element.tag)
            return :empty if NON_CONTENT_TAGS.include?(element.tag)
            name_status(element, visited)
          end

          sig { params(element: TemplateElements::Element).returns(Symbol) }
          def image_status(element)
            alt = element.attribute("alt")
            return :empty unless alt && !alt.bare
            value = attribute_text(alt)
            return :unknown if dynamic?(value)
            value.strip.empty? ? :empty : :named
          end

          sig { params(element: TemplateElements::Element).returns(Symbol) }
          def visibility(element)
            cached = @visibility_cache[element]
            return cached if cached
            parent_state = element.parent ? visibility(T.must(element.parent)) : :visible
            result = if parent_state == :hidden
                       :hidden
                     else
                       own = own_visibility(element)
                       if own == :hidden then :hidden
                       elsif own == :unknown || parent_state == :unknown then :unknown
                       else :visible
                       end
                     end
            @visibility_cache[element] = result
          end

          sig { params(element: TemplateElements::Element).returns(Symbol) }
          def own_visibility(element)
            %w[hidden inert].each do |name|
              state = boolean_visibility(element, name)
              return state if state != :visible
            end
            aria = element.attribute("aria-hidden")
            return :visible unless aria
            return :unknown if aria.bare
            value = attribute_text(aria)
            return :unknown if dynamic?(value)
            value.strip.downcase == "true" ? :hidden : :visible
          end

          sig { params(element: TemplateElements::Element, name: String).returns(Symbol) }
          def boolean_visibility(element, name)
            attribute = element.attribute(name)
            return :visible unless attribute
            return :hidden if attribute.bare
            value = attribute_text(attribute)
            return :unknown if dynamic?(value)
            value.strip.downcase == "false" ? :visible : :hidden
          end

          sig { params(value: String).returns(T::Boolean) }
          def dynamic?(value)
            !@parser.scan(value, "attribute", validate: false).empty?
          rescue TemplateExpressionError
            true
          end

          sig { params(attribute: TemplateElements::Attribute).returns(String) }
          def attribute_text(attribute) = CGI.unescapeHTML(@template.byteslice(attribute.value_start, [attribute.value_end - attribute.value_start, 0].max).to_s)
          sig { params(segment: TemplateElements::TextSegment).returns(String) }
          def text_value(segment) = CGI.unescapeHTML(@template.byteslice(segment.start, [segment.finish - segment.start, 0].max).to_s)

          sig { params(element: TemplateElements::Element, severity: Severity, rule: String, message: String, suggestion: String).returns(Diagnostic) }
          def issue(element, severity, rule, message, suggestion)
            first = @source_start + @decoded.source_offset(element.name_start)
            last = @source_start + @decoded.source_offset(element.name_end)
            start_line, start_column = Accessibility.position(@source, first)
            end_line, end_column = Accessibility.position(@source, last)
            Diagnostic.new(path: @file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: rule, message: message, suggestion: suggestion)
          end
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
        def self.direct_html(node)
          body = node.child_by_field_name("body")
          return nil unless body
          body.each_named_child do |child|
            next if %w[class module singleton_class].include?(child.type)
            return child if child.type == "method" && child.child_by_field_name("name")&.text == "html"
          end
          nil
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
