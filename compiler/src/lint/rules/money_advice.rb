# typed: strict

require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/template_expression"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module MoneyAdvice
        extend T::Sig
        RULE = T.let("money/float-to-minor-units", String)
        MESSAGE = T.let("MochiFormat.currency receives rounded scaled major units; use MochiMoney to accumulate exact minor units and a named round_* mode once at display; this is a review prompt, not proof that the total is wrong", String)
        SUGGESTION = T.let("Accumulate exact minor units in MochiMoney, apply one named round_* mode at the display boundary, then pass the Integer to MochiFormat.currency.", String)

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          severity = config.settings_for(RULE).severity
          return [] unless severity
          output = T.let([], T::Array[Diagnostic])
          files.each do |file|
            source = File.read(file.absolute_path)
            parser = TreeSitter::RubyParser.new
            tree = parser.parse(source)
            walk_currency(tree.root_node) do |conversion|
              output << diagnostic(file, source, conversion.start_byte, conversion.end_byte, severity)
            end
            TreeSitter::ClassExtractor.extract_class_decls(tree.root_node).each do |decl|
              next unless decl.class?
              component = project_index&.class_info(decl.qualified_name)
              next unless component ? component.component? : decl.component?
              method = direct_html(decl.node)
              next unless method
              info = TreeSitter::StringExtractor.template_content_info(method)
              next unless info
              content_start = T.cast(info[0], Integer)
              raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
              decoded = TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
              content = decoded.text
              expression_parser = TemplateExpressionParser.new
              expression_parser.scan(content, "template", validate: false).each do |expression|
                expression_tree = parser.parse(expression.source)
                begin
                  inner_start = expression.template_start + 1
                  inner_start += 1 while inner_start < expression.template_end && content.getbyte(inner_start) && TemplateExpressionParser.whitespace?(T.must(content.getbyte(inner_start)))
                  walk_currency(expression_tree.root_node) do |conversion|
                    first = content_start + decoded.source_offset(inner_start + conversion.start_byte)
                    last = content_start + decoded.source_offset(inner_start + conversion.end_byte)
                    output << diagnostic(file, source, first, last, severity)
                  end
                ensure
                  expression_tree.close
                end
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(output)
        end

        sig { params(node: TreeSitter::Node, block: T.proc.params(node: TreeSitter::Node).void).void }
        def self.walk_currency(node, &block)
          if currency_call?(node)
            first = first_argument(node)
            yield first if first && direct_conversion?(first)
          end
          node.each_named_child { |child| walk_currency(child, &block) }
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.currency_call?(node)
          return false unless node.type == "call"
          receiver = node.child_by_field_name("receiver")
          method = node.child_by_field_name("method")
          return false unless receiver && method
          %w[constant scope_resolution].include?(receiver.type) && receiver.text.delete_prefix("::") == "MochiFormat" && method.text == "currency"
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(TreeSitter::Node)) }
        def self.first_argument(node)
          arguments = node.child_by_field_name("arguments")
          arguments && arguments.named_child_count.positive? ? arguments.named_child(0) : nil
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.direct_conversion?(node)
          current = unwrap(node)
          saw_to_i = T.let(false, T::Boolean)
          while current.type == "call" && method_name(current) == "to_i"
            receiver = current.child_by_field_name("receiver")
            break unless receiver
            saw_to_i = true
            current = unwrap(receiver)
          end
          return true if rounded_multiply?(current)
          saw_to_i && multiplied?(current)
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.rounded_multiply?(node)
          return false unless node.type == "call" && method_name(node) == "round"
          args = node.child_by_field_name("arguments")
          if args && args.named_child_count.positive?
            return false unless args.named_child_count == 1
            argument = args.named_child(0)
            return false unless argument.type == "integer" && argument.text.delete("_") == "0"
          end
          receiver = node.child_by_field_name("receiver")
          receiver ? multiplied?(unwrap(receiver)) : false
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.multiplied?(node)
          return false unless node.type == "binary" && node.child_count > 1 && node.child(1).text == "*"
          !!(node.child_by_field_name("left") && node.child_by_field_name("right"))
        end

        sig { params(node: TreeSitter::Node).returns(T.nilable(String)) }
        def self.method_name(node) = node.child_by_field_name("method")&.text

        sig { params(node: TreeSitter::Node).returns(TreeSitter::Node) }
        def self.unwrap(node)
          while node.type == "parenthesized_statements" && node.named_child_count == 1
            node = node.named_child(0)
          end
          node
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

        sig { params(file: SourceFile, source: String, first: Integer, last: Integer, severity: Severity).returns(Diagnostic) }
        def self.diagnostic(file, source, first, last, severity)
          prefix = source.byteslice(0, [first, 0].max).to_s
          suffix = source.byteslice(0, [last, 0].max).to_s
          start_line = prefix.count("\n") + 1
          end_line = suffix.count("\n") + 1
          start_column = prefix.split("\n", -1).last.to_s.length + 1
          end_column = suffix.split("\n", -1).last.to_s.length + 1
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: RULE, message: MESSAGE, suggestion: SUGGESTION)
        end
      end
    end
  end
end
