# typed: strict

require "set"
require "sorbet-runtime"
require_relative "../../tree-sitter/ruby_parser"
require_relative "../../tree-sitter/class_extractor"
require_relative "../../tree-sitter/string_extractor"
require_relative "../../html/each_processor"
require_relative "../diagnostic"
require_relative "../project_index"
require_relative "../template_source"

module Mochi
  module Lint
    module Rules
      module RowIdentity
        extend T::Sig
        RULE = T.let("templates/unstable-key", String)
        REORDERING = T.let(Set.new(%w[sort sort! sort_by sort_by! reverse reverse! shuffle shuffle! select select! filter filter! reject reject!]).freeze, T::Set[String])
        IDENTITY_KEYS = T.let(Set.new(%w[key id]).freeze, T::Set[String])
        LITERAL_TYPES = T.let(Set.new(%w[array bare_string bare_symbol character chained_string delimited_symbol false float integer nil regex simple_symbol string string_array symbol_array true]).freeze, T::Set[String])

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
              raw_template = source.byteslice(content_start, [T.cast(info[1], Integer) - content_start, 0].max).to_s
              decoded = TemplateSource.decode(raw_template, single_quoted: T.cast(info[2], T::Boolean))
              template = decoded.text
              blocks = EachProcessor.extract_each_blocks(template)
              blocks.each do |block|
                key = block.loop_def.key_expression
                message = if key && (name = index_key(block, blocks, key))
                            "each row key uses loop index '#{name}'; positional identity can associate drafts, focus, or child state with another record after reorder"
                          elsif !key && (method_name = reordered_literal(parser, block.loop_def.array_name))
                            "each row expression '#{block.loop_def.array_name}' uses '#{method_name}' on literal rows without a key or id; positional identity can associate drafts, focus, or child state with another record after reorder"
                          end
                next unless message
                first = content_start + decoded.source_offset(char_to_byte(template, block.start_pos))
                content_first = content_start + decoded.source_offset(char_to_byte(template, block.content_start_pos))
                output << diagnostic(file, source, first, content_first, severity, message, "Add an explicit key using a stable domain identity.")
              end
            end
          ensure
            tree&.close
            parser&.close
          end
          Diagnostics.sort(output)
        end

        sig { params(block: EachBlock, blocks: T::Array[EachBlock], key: String).returns(T.nilable(String)) }
        def self.index_key(block, blocks, key)
          parser = TreeSitter::RubyParser.new
          tree = parser.parse(key)
          root = tree.root_node
          return nil if root.has_error? || root.named_child_count != 1
          node = unwrap(root.named_child(0))
          return nil unless node.type == "identifier"
          name = node.text
          chain = T.let([block], T::Array[EachBlock])
          current = block
          loop do
            parent = blocks.select { |candidate| candidate != current && candidate.start_pos < current.start_pos && candidate.end_pos > current.end_pos }.max_by(&:start_pos)
            break unless parent
            chain << parent
            current = parent
          end
          bindings = T.let({}, T::Hash[String, Symbol])
          chain.reverse_each do |entry|
            item = entry.loop_def.item_name
            index = entry.loop_def.index_name || "index"
            bindings[item] = :item
            bindings[index] = :index unless index == item
            bindings["index"] = :index unless index == "index" || item == "index"
          end
          bindings[name] == :index ? name : nil
        ensure
          tree&.close
          parser&.close
        end

        sig { params(parser: TreeSitter::RubyParser, expression: String).returns(T.nilable(String)) }
        def self.reordered_literal(parser, expression)
          tree = parser.parse(expression)
          root = tree.root_node
          return nil if root.has_error? || root.named_child_count != 1
          current = unwrap(root.named_child(0))
          methods = T.let([], T::Array[String])
          while current.type == "call"
            method = current.child_by_field_name("method")
            receiver = current.child_by_field_name("receiver")
            return nil unless method && receiver
            methods << method.text
            current = unwrap(receiver)
          end
          method_name = methods.last
          return nil unless method_name && REORDERING.include?(method_name) && literal_rows_without_identity?(current)
          method_name
        ensure
          tree&.close
        end

        sig { params(node: TreeSitter::Node).returns(T::Boolean) }
        def self.literal_rows_without_identity?(node)
          if %w[string_array symbol_array].include?(node.type)
            return node.named_child_count.positive?
          end
          return false unless node.type == "array"
          elements = T.let([], T::Array[TreeSitter::Node])
          node.each_named_child { |child| elements << child }
          return false if elements.empty?
          missing = T.let(false, T::Boolean)
          elements.each do |item|
            identity = row_identity(item)
            return false if identity == :unknown
            missing = true if identity == :missing
          end
          missing
        end

        sig { params(node: TreeSitter::Node).returns(Symbol) }
        def self.row_identity(node)
          node = unwrap(node)
          return hash_identity(node) if node.type == "hash"
          return :unknown if %w[call constant element_reference identifier instance_variable scope_resolution self super].include?(node.type)
          LITERAL_TYPES.include?(node.type) ? :missing : :unknown
        end

        sig { params(node: TreeSitter::Node).returns(Symbol) }
        def self.hash_identity(node)
          unknown_key = T.let(false, T::Boolean)
          node.each_named_child do |child|
            return :unknown if child.type == "hash_splat_argument"
            next unless child.type == "pair"
            name = key_name(child.child_by_field_name("key"))
            if name
              return :present if IDENTITY_KEYS.include?(name)
            else
              unknown_key = true
            end
          end
          unknown_key ? :unknown : :missing
        end

        sig { params(node: T.nilable(TreeSitter::Node)).returns(T.nilable(String)) }
        def self.key_name(node)
          return nil unless node
          case node.type
          when "hash_key_symbol", "bare_symbol" then node.text
          when "simple_symbol" then node.text.delete_prefix(":")
          when "string", "delimited_symbol"
            child = node.named_child_count.positive? ? node.named_child(0) : nil
            child && child.type == "string_content" ? child.text : nil
          end
        end

        sig { params(node: TreeSitter::Node).returns(TreeSitter::Node) }
        def self.unwrap(node)
          while node.type == "parenthesized_statements" && node.named_child_count == 1
            node = node.named_child(0)
          end
          node
        end

        sig { params(text: String, char_offset: Integer).returns(Integer) }
        def self.char_to_byte(text, char_offset) = text[0...char_offset].to_s.bytesize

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

        sig { params(file: SourceFile, source: String, first: Integer, last: Integer, severity: Severity, message: String, suggestion: String).returns(Diagnostic) }
        def self.diagnostic(file, source, first, last, severity, message, suggestion)
          start_line, start_column = position(source, first)
          end_line, end_column = position(source, last)
          Diagnostic.new(path: file.relative_path, start_line: start_line, start_column: start_column, end_line: end_line, end_column: end_column, start_byte: first, end_byte: last, severity: severity, rule: RULE, message: message, suggestion: suggestion)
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
