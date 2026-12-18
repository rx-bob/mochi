# typed: strict

require "cgi"
require "json"
require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/property_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/template_expression"
require_relative "../template_elements"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module ChildProps
        extend T::Sig
        RULE = T.let("correctness/child-props", String)
        INTEGER_TEXT = T.let(/\A-?\d+\z/, Regexp)
        FLOAT_TEXT = T.let(/\A-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?\z/, Regexp)
        MAX_SAFE_INTEGER = T.let(9_007_199_254_740_991, Integer)

        class Component
          extend T::Sig
          sig { returns(String) }; attr_reader :tag, :path, :source
          sig { returns(Integer) }; attr_reader :base
          sig { returns(T::Array[TreeSitter::PropDeclaration]) }; attr_reader :props
          sig { params(tag: String, path: String, source: String, base: Integer, props: T::Array[TreeSitter::PropDeclaration]).void }
          def initialize(tag, path, source, base, props)
            @tag = T.let(tag, String)
            @path = T.let(path, String)
            @source = T.let(source, String)
            @base = T.let(base, Integer)
            @props = T.let(props, T::Array[TreeSitter::PropDeclaration])
          end
        end

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          severity = config.settings_for(RULE).severity
          return [] unless severity
          components = T.let({}, T::Hash[String, Component])
          sources = T.let({}, T::Hash[String, [SourceFile, String]])
          files.each { |file| sources[file.absolute_path] = [file, File.read(file.absolute_path)] }
          if project_index
            project_index.classes.each_value do |info|
              next unless info.component? && !info.props.empty?
              tag = T.must(info.tag_name)
              components[tag] ||= Component.new(tag, info.path, "", 0, info.props)
            end
          else
            files.each do |file|
              source = T.must(sources[file.absolute_path])[1]
              parser = TreeSitter::RubyParser.new
              tree = parser.parse(source)
              TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
                next unless decl.class? && decl.component? && decl.tag_name
                props = TreeSitter::PropertyExtractor.extract_props_from_class(decl.node, file.relative_path)
                next if props.empty?
                components[T.must(decl.tag_name)] ||= Component.new(T.must(decl.tag_name), file.relative_path, source, decl.start_byte, props)
              end
            ensure
              tree&.close
              parser&.close
            end
          end

          results = T.let([], T::Array[Diagnostic])
          files.each do |file|
            source = T.must(sources[file.absolute_path])[1]
            parser = TreeSitter::RubyParser.new
            tree = parser.parse(source)
            TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
              next unless decl.class? && decl.component?
              method = direct_html_method(decl.node)
              next unless method
              info = TreeSitter::StringExtractor.template_content_info(method)
              next unless info
              start = T.cast(info[0], Integer)
              raw_html = source.byteslice(start, [T.cast(info[1], Integer) - start, 0].max).to_s
              decoded = TemplateSource.decode(raw_html, single_quoted: T.cast(info[2], T::Boolean))
              html = decoded.text
              TemplateElements.scan(html).elements.each do |element|
                child = components[element.tag]
                next unless child
                attributes = element.attributes
                names = attributes.each_with_object({}) do |attribute, found|
                  key = normalize_name(attribute.name)
                  found[key] = attribute
                end
                child.props.each do |prop|
                  attribute = names[prop.name]
                  unless attribute
                    next if element.dynamic_attributes || !prop.required
                    results << make_diagnostic(file, source, start + decoded.source_offset(element.name_start), start + decoded.source_offset(element.name_end), severity, "required prop '#{prop.name}' is missing on <#{child.tag}> (declared as #{prop.type_name} at #{location(child, prop)})", "pass #{prop.name.tr("_", "-")}=\"...\" on <#{child.tag}> or declare a default for '#{prop.name}'")
                    next
                  end
                  next if attribute.name.downcase.start_with?("bind:")
                  value = CGI.unescapeHTML(html.byteslice(attribute.value_start, [attribute.value_end - attribute.value_start, 0].max).to_s)
                  problem = literal_problem(prop, value, attribute.bare, TemplateExpressionParser.new)
                  next unless problem
                  issue_start = attribute.bare || value.empty? ? attribute.name_start : attribute.start
                  results << make_diagnostic(file, source, start + decoded.source_offset(issue_start), start + decoded.source_offset(attribute.finish), severity, "prop '#{prop.name}' on <#{child.tag}> #{problem} (declared as #{prop.type_name} at #{location(child, prop)})", suggestion(prop))
                end
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(results)
        end

        sig { params(name: String).returns(String) }
        def self.normalize_name(name)
          key = name.downcase.sub(/\Abind:/, "")
          key.tr("-", "_")
        end

        sig { params(prop: TreeSitter::PropDeclaration, value: String, bare: T::Boolean, parser: TemplateExpressionParser).returns(T.nilable(String)) }
        def self.literal_problem(prop, value, bare, parser)
          dynamic = dynamic_text?(value, parser)
          case prop.type
          when "string" then nil
          when "boolean"
            return nil if bare || value.empty? || dynamic || %w[true false].include?(value)
            "expects a Boolean text value 'true', 'false', or an empty attribute, got #{value.inspect}"
          when "integer"
            return nil if dynamic
            return "expects an Integer text value, got #{value.inspect}" unless INTEGER_TEXT.match?(value)
            integer = T.let((Integer(value, 10) rescue nil), T.nilable(Integer))
            integer && integer >= T.cast(-(2**63), Integer) && integer <= T.cast((2**63 - 1), Integer) ? nil : "Integer #{value} is outside the signed 64-bit range"
          when "float"
            return nil if dynamic || %w[Infinity -Infinity NaN].include?(value) || FLOAT_TEXT.match?(value)
            "expects a Float text value, got #{value.inspect}"
          when "array", "hash"
            collection_problem(prop, value, dynamic)
          end
        rescue ArgumentError
          nil
        end

        sig { params(value: String, parser: TemplateExpressionParser).returns(T::Boolean) }
        def self.dynamic_text?(value, parser)
          return true if value.include?("{{")
          !parser.scan(value, "attribute", validate: false).empty?
        rescue TemplateExpressionError
          true
        end

        sig { params(prop: TreeSitter::PropDeclaration, value: String, dynamic: T::Boolean).returns(T.nilable(String)) }
        def self.collection_problem(prop, value, dynamic)
          parsed = JSON.parse(value.strip)
          return "expects a JSON array, got #{value.inspect}" if prop.type == "array" && !parsed.is_a?(Array)
          return "expects a JSON object, got #{value.inspect}" if prop.type == "hash" && !parsed.is_a?(Hash)
          number_problem(parsed)
        rescue JSON::ParserError
          dynamic ? nil : "expects JSON #{prop.type} text, got #{value.inspect}"
        end

        sig { params(value: T.untyped).returns(T.nilable(String)) }
        def self.number_problem(value)
          case value
          when Integer
            "contains an Integer outside JavaScript's exact number range" if value.abs > MAX_SAFE_INTEGER
          when Float
            "contains a non-finite Float" unless value.finite?
          when Array
            value.each do |item|
              issue = number_problem(item)
              return issue if issue
            end
            nil
          when Hash
            value.each_value do |item|
              issue = number_problem(item)
              return issue if issue
            end
            nil
          end
        end

        sig { params(prop: TreeSitter::PropDeclaration).returns(String) }
        def self.suggestion(prop)
          case prop.type
          when "string" then "pass any text for prop '#{prop.name}'"
          when "integer" then "use an integer text value inside the signed 64-bit range for prop '#{prop.name}'"
          when "float" then "use a decimal, Infinity, -Infinity, or NaN text value for prop '#{prop.name}'"
          when "boolean" then "use 'true', 'false', or an empty attribute for prop '#{prop.name}'"
          when "array" then "use JSON array text such as [1,2] for prop '#{prop.name}'"
          else "use JSON object text such as {\"key\":1} for prop '#{prop.name}'"
          end
        end

        sig { params(component: Component, prop: TreeSitter::PropDeclaration).returns(String) }
        def self.location(component, prop) = component.path.empty? ? "line #{prop.line}" : "#{component.path}:#{prop.line}"

        sig { params(file: SourceFile, source: String, first: Integer, last: Integer, severity: Severity, message: String, suggestion: String).returns(Diagnostic) }
        def self.make_diagnostic(file, source, first, last, severity, message, suggestion)
          start_line, start_column = position(source, first)
          end_line, end_column = position(source, last)
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: RULE, message: message, suggestion: suggestion)
        end

        sig { params(source: String, offset: Integer).returns([Integer, Integer]) }
        def self.position(source, offset)
          prefix = source.byteslice(0, [offset, 0].max).to_s
          [prefix.count("\n") + 1, prefix.split("\n", -1).last.to_s.length + 1]
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
        def self.direct_html_method(node)
          body = node.child_by_field_name("body")
          return nil unless body
          body.each_named_child do |child|
            next if %w[class module singleton_class].include?(child.type)
            return child if child.type == "method" && child.child_by_field_name("name")&.text == "html"
          end
          nil
        end
      end
    end
  end
end
