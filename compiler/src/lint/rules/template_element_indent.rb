# typed: strict

require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../template_elements"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module TemplateElementIndent
        extend T::Sig
        RULE = T.let("style/template-element-indent", String)

        sig { params(files: T::Array[SourceFile], config: Config, project_index: T.nilable(ProjectIndex)).returns(T::Array[Diagnostic]) }
        def self.diagnostics(files, config, project_index = nil)
          severity = config.settings_for(RULE).severity
          return [] unless severity
          output = T.let([], T::Array[Diagnostic])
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
              content_start = T.cast(info[0], Integer)
              raw_content = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
              decoded = TemplateSource.decode(raw_content, single_quoted: T.cast(info[2], T::Boolean))
              content = decoded.text
              TemplateElements.scan(content).elements.each do |element|
                close_start = element.close_start
                end_byte = element.end_byte
                next unless close_start && end_byte && close_start > element.finish
                open_source = content_start + decoded.source_offset(element.start)
                close_source = content_start + decoded.source_offset(close_start)
                next unless line_leading?(source, open_source)
                open_line, open_column = position(source, open_source)
                close_line, close_column = position(source, close_source)
                next if open_line == close_line || open_column == close_column
                first = close_source
                last = content_start + decoded.source_offset(end_byte)
                output << diagnostic(file, source, first, last, severity,
                  "closing tag indentation does not match its opening tag", "Align </#{element.tag}> with <#{element.tag}>.")
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(output)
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

        sig { params(source: String, offset: Integer).returns(T::Boolean) }
        def self.line_leading?(source, offset)
          before = source.byteslice(0, [offset, 0].max).to_s
          prefix = before.split("\n", -1).last.to_s
          prefix.each_char.all? { |char| char == " " || char == "\t" }
        end

        sig { params(file: SourceFile, source: String, first: Integer, last: Integer, severity: Severity, message: String, suggestion: String).returns(Diagnostic) }
        def self.diagnostic(file, source, first, last, severity, message, suggestion)
          start_line, start_column = position(source, first)
          end_line, end_column = position(source, last)
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: RULE, message: message, suggestion: suggestion)
        end
      end
    end
  end
end
