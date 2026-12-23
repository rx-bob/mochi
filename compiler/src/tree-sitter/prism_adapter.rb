# typed: strict

require "prism"
require "sorbet-runtime"

module Mochi
  module TreeSitter
    module PrismAdapter
      BINARY_OPERATORS = T.let(%i[
        + - * / % ** == != === <=> < <= > >= << >> & | ^ =~ !~
      ].freeze, T::Array[Symbol])

      UNARY_OPERATORS = T.let(%i[-@ +@ ! ~].freeze, T::Array[Symbol])

      OPERATOR_METHOD_NAMES = T.let(%w[
        + - * / % ** == != === <=> < <= > >= << >> & | ^ ~ =~ !~ ! [] []= +@ -@ ~@ `
      ].freeze, T::Array[String])

      ERROR_CONTAINER_TYPES = T.let(%w[
        program body_statement class module singleton_class method singleton_method
        hash array call argument_list if elsif else unless while until case case_match
        when in for begin rescue ensure block do_block parenthesized_statements
      ].freeze, T::Array[String])

      class Point
        extend T::Sig

        sig { returns(Integer) }
        attr_reader :row, :column

        sig { params(row: Integer, column: Integer).void }
        def initialize(row, column)
          @row = T.let(row, Integer)
          @column = T.let(column, Integer)
        end
      end

      class VirtualNode
        extend T::Sig

        sig { returns(String) }
        attr_reader :node_type

        sig { returns(Integer) }
        attr_reader :start_byte, :end_byte

        sig { returns(T::Boolean) }
        attr_reader :is_missing, :has_err

        sig { returns(T.nilable(T::Array[Node])) }
        attr_accessor :named_children_cache, :all_children_cache

        sig { returns(T.nilable(T::Hash[String, Node])) }
        attr_accessor :fields_cache

        sig do
          params(
            node_type: String,
            start_byte: Integer,
            end_byte: Integer,
            is_missing: T::Boolean,
            has_err: T::Boolean
          ).void
        end
        def initialize(node_type, start_byte, end_byte, is_missing: false, has_err: false)
          @node_type = T.let(node_type, String)
          @start_byte = T.let(start_byte, Integer)
          @end_byte = T.let(end_byte, Integer)
          @is_missing = T.let(is_missing, T::Boolean)
          @has_err = T.let(has_err, T::Boolean)
          @named_children_cache = T.let(nil, T.nilable(T::Array[Node]))
          @all_children_cache = T.let(nil, T.nilable(T::Array[Node]))
          @fields_cache = T.let(nil, T.nilable(T::Hash[String, Node]))
        end
      end

      class Node
        extend T::Sig

        sig { returns(T.untyped) }
        attr_reader :raw

        sig { returns(String) }
        attr_reader :source

        sig { params(raw: T.untyped, source: String, owner: T.nilable(Tree)).void }
        def initialize(raw, source, owner = nil)
          @raw = T.let(raw, T.untyped)
          @source = T.let(source, String)
          @owner = T.let(owner, T.nilable(Tree))
          @type_cache = T.let(nil, T.nilable(String))
          @start_byte_cache = T.let(nil, T.nilable(Integer))
          @end_byte_cache = T.let(nil, T.nilable(Integer))
          @named_children_cache = T.let(nil, T.nilable(T::Array[Node]))
          @all_children_cache = T.let(nil, T.nilable(T::Array[Node]))
          @built_fields = T.let(false, T::Boolean)
          @fields_cache = T.let(nil, T.nilable(T::Hash[String, Node]))
        end

        sig { returns(String) }
        def type
          @type_cache ||= compute_type
        end

        sig { returns(T::Boolean) }
        def null?
          @raw.nil?
        end

        sig { returns(Integer) }
        def child_count
          return 0 if null?

          all_children.length
        end

        sig { returns(Integer) }
        def named_child_count
          return 0 if null?

          named_children.length
        end

        sig { params(index: Integer).returns(Node) }
        def child(index)
          return null_node if null? || index.negative?

          all_children[index] || null_node
        end

        sig { params(index: Integer).returns(Node) }
        def named_child(index)
          return null_node if null? || index.negative?

          named_children[index] || null_node
        end

        sig { params(field_name: String).returns(T.nilable(Node)) }
        def child_by_field_name(field_name)
          return nil if null?

          ensure_built_children_and_fields
          @fields_cache&.[](field_name)
        end

        sig { returns(String) }
        def text
          return "" if null?

          @source.byteslice(start_byte, end_byte - start_byte) || ""
        end

        sig { returns(Integer) }
        def start_byte
          @start_byte_cache ||= compute_start_byte
        end

        sig { returns(Integer) }
        def end_byte
          @end_byte_cache ||= compute_end_byte
        end

        sig { returns(T::Boolean) }
        def has_error?
          return false if null?
          return true if missing? || type == "ERROR"

          owner = @owner
          return false unless owner && owner.has_errors?
          return true if type == "program"

          s = start_byte
          e = end_byte
          if owner.has_missing_node?
            owner.missing_ranges.any? { |ms, me| ms >= s && me <= e }
          else
            marker = owner.fallback_error_node
            if marker && marker.start_byte >= s && marker.end_byte <= e
              # Only report true if marker actually sits under this node (strictly or as its host)
              return true if named_children.any? { |child| child.type == "ERROR" || child.has_error? }
            end
            owner.errors.any? do |err|
              es = err.location.start_offset
              ee = err.location.end_offset
              es >= s && ee <= e && (es < e || ee > s)
            end
          end
        end

        sig { returns(T::Boolean) }
        def missing?
          return false if null?
          return @raw.is_missing if @raw.is_a?(VirtualNode)

          @raw.is_a?(Prism::MissingNode)
        end

        sig { returns(Point) }
        def start_point
          point_at(start_byte)
        end

        sig { returns(Point) }
        def end_point
          point_at(end_byte)
        end

        sig { returns(String) }
        def to_s
          return "(null)" if null?
          return "(MISSING)" if missing?

          children = named_children
          return "(#{type})" if children.empty?

          "(#{type} #{children.map(&:to_s).join(" ")})"
        end

        sig { params(block: T.proc.params(node: Node).void).void }
        def each_child(&block)
          children = all_children
          i = 0
          while i < children.length
            yield T.must(children[i])
            i += 1
          end
        end

        sig { params(block: T.proc.params(node: Node).void).void }
        def each_named_child(&block)
          children = named_children
          i = 0
          while i < children.length
            yield T.must(children[i])
            i += 1
          end
        end

        protected

        sig { returns(T::Array[Node]) }
        def named_children
          ensure_built_children_and_fields
          T.must(@named_children_cache)
        end

        sig { returns(T::Array[Node]) }
        def all_children
          ensure_built_children_and_fields
          @all_children_cache || T.must(@named_children_cache)
        end

        private

        sig { returns(Node) }
        def null_node
          Node.new(nil, @source, @owner)
        end

        sig { params(byte_offset: Integer).returns(Point) }
        def point_at(byte_offset)
          owner = @owner
          return owner.point_at(byte_offset) if owner

          line_starts = Tree.build_line_starts(@source)
          Tree.compute_point(line_starts, @source.bytesize, byte_offset)
        end

        sig { params(raw_node: T.untyped).returns(Node) }
        def wrap(raw_node)
          Node.new(raw_node, @source, @owner)
        end

        sig do
          params(
            node_type: String,
            start_b: Integer,
            end_b: Integer,
            named: T::Array[Node],
            fields: T.nilable(T::Hash[String, Node]),
            all: T.nilable(T::Array[Node]),
            is_missing: T::Boolean,
            has_err: T::Boolean
          ).returns(Node)
        end
        def make_virtual(node_type, start_b, end_b, named: [], fields: nil, all: nil, is_missing: false, has_err: false)
          v = VirtualNode.new(node_type, start_b, end_b, is_missing: is_missing, has_err: has_err)
          v.named_children_cache = named
          v.all_children_cache = all
          v.fields_cache = fields
          Node.new(v, @source, @owner)
        end

        sig { params(prism_node: T.untyped).returns(T::Boolean) }
        def heredoc_raw?(prism_node)
          return false unless prism_node.is_a?(Prism::StringNode) ||
                              prism_node.is_a?(Prism::InterpolatedStringNode) ||
                              prism_node.is_a?(Prism::XStringNode) ||
                              prism_node.is_a?(Prism::InterpolatedXStringNode)

          opening = prism_node.opening_loc
          !!(!opening.nil? && opening.slice.start_with?("<<"))
        end

        sig { params(prism_node: T.untyped).returns(Integer) }
        def compute_raw_start(prism_node)
          return prism_node.start_byte if prism_node.is_a?(VirtualNode)
          return prism_node.location.start_offset if prism_node.is_a?(Prism::Comment)

          if prism_node.is_a?(Prism::SymbolNode) && prism_node.opening_loc.nil? && prism_node.closing_loc&.slice == ":"
            return prism_node.value_loc ? prism_node.value_loc.start_offset : prism_node.location.start_offset
          end

          if prism_node.is_a?(Prism::SymbolNode) && prism_node.opening_loc && prism_node.closing_loc&.slice&.end_with?(":")
            return prism_node.opening_loc.start_offset
          end

          if heredoc_raw?(prism_node)
            return prism_node.opening_loc.start_offset
          end

          prism_node.location.start_offset
        end

        sig { params(prism_node: T.untyped).returns(Integer) }
        def compute_raw_end(prism_node)
          return prism_node.end_byte if prism_node.is_a?(VirtualNode)
          return prism_node.location.end_offset if prism_node.is_a?(Prism::Comment)

          if prism_node.is_a?(Prism::SymbolNode) && prism_node.opening_loc.nil? && prism_node.closing_loc&.slice == ":"
            return prism_node.value_loc ? prism_node.value_loc.end_offset : prism_node.location.end_offset
          end

          if prism_node.is_a?(Prism::SymbolNode) && prism_node.opening_loc && prism_node.closing_loc&.slice&.end_with?(":")
            return prism_node.closing_loc.end_offset - 1
          end

          if heredoc_raw?(prism_node)
            return prism_node.opening_loc.end_offset
          end

          prism_node.location.end_offset
        end

        sig { returns(Integer) }
        def compute_start_byte
          return 0 if null?
          return @raw.start_byte if @raw.is_a?(VirtualNode)

          if @raw.is_a?(Prism::ProgramNode)
            ensure_built_children_and_fields
            return @start_byte_cache if @start_byte_cache
            return 0
          end

          if @raw.is_a?(Prism::StatementsNode)
            ensure_built_children_and_fields
            return @start_byte_cache if @start_byte_cache
          end

          compute_raw_start(@raw)
        end

        sig { returns(Integer) }
        def compute_end_byte
          return 0 if null?
          return @raw.end_byte if @raw.is_a?(VirtualNode)

          if @raw.is_a?(Prism::ProgramNode)
            ensure_built_children_and_fields
            return @end_byte_cache if @end_byte_cache
            return @source.bytesize
          end

          if @raw.is_a?(Prism::StatementsNode)
            ensure_built_children_and_fields
            return @end_byte_cache if @end_byte_cache
          end

          compute_raw_end(@raw)
        end

        sig { returns(String) }
        def compute_type
          return "" if null?
          return @raw.node_type if @raw.is_a?(VirtualNode)
          return "comment" if @raw.is_a?(Prism::Comment)

          case @raw
          when Prism::ProgramNode then "program"
          when Prism::StatementsNode then "body_statement"
          when Prism::ClassNode then "class"
          when Prism::ModuleNode then "module"
          when Prism::SingletonClassNode then "singleton_class"
          when Prism::DefNode then @raw.receiver ? "singleton_method" : "method"
          when Prism::ParametersNode then "method_parameters"
          when Prism::BlockParametersNode then "block_parameters"
          when Prism::RequiredParameterNode then "identifier"
          when Prism::OptionalParameterNode then "optional_parameter"
          when Prism::RestParameterNode then "splat_parameter"
          when Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode then "keyword_parameter"
          when Prism::KeywordRestParameterNode then "hash_splat_parameter"
          when Prism::BlockParameterNode then "block_parameter"
          when Prism::ForwardingParameterNode then "forward_parameter"
          when Prism::NoKeywordsParameterNode then "no_keywords_parameter"
          when Prism::CallNode then classify_call(@raw)
          when Prism::ArgumentsNode then "argument_list"
          when Prism::BlockNode then @raw.opening_loc.slice == "do" ? "do_block" : "block"
          when Prism::BlockArgumentNode then "block_argument"
          when Prism::LambdaNode then "lambda"
          when Prism::SuperNode then "call"
          when Prism::ForwardingSuperNode then @raw.block ? "call" : "super"
          when Prism::YieldNode then "yield"
          when Prism::ReturnNode then "return"
          when Prism::BreakNode then "break"
          when Prism::NextNode then "next"
          when Prism::RedoNode then "redo"
          when Prism::RetryNode then "retry"
          when Prism::ForwardingArgumentsNode then "forward_argument"
          when Prism::StringNode
            heredoc_raw?(@raw) ? "heredoc_beginning" : "string"
          when Prism::InterpolatedStringNode
            if heredoc_raw?(@raw)
              "heredoc_beginning"
            elsif @raw.opening_loc.nil? && @raw.closing_loc.nil?
              "chained_string"
            else
              "string"
            end
          when Prism::XStringNode, Prism::InterpolatedXStringNode
            heredoc_raw?(@raw) ? "heredoc_beginning" : "subshell"
          when Prism::RegularExpressionNode, Prism::InterpolatedRegularExpressionNode then "regex"
          when Prism::SymbolNode then classify_symbol(@raw)
          when Prism::InterpolatedSymbolNode then "delimited_symbol"
          when Prism::EmbeddedStatementsNode, Prism::EmbeddedVariableNode then "interpolation"
          when Prism::ArrayNode then classify_array(@raw)
          when Prism::HashNode then "hash"
          when Prism::AssocNode
            ((@raw.operator_loc.nil? || @raw.operator_loc.length.zero?) && @raw.value.is_a?(Prism::MissingNode)) ? "ERROR" : "pair"
          when Prism::AssocSplatNode then "hash_splat_argument"
          when Prism::SplatNode then "splat_argument"
          when Prism::ParenthesesNode then "parenthesized_statements"
          when Prism::ConstantReadNode, Prism::ConstantTargetNode then "constant"
          when Prism::ConstantPathNode, Prism::ConstantPathTargetNode then "scope_resolution"
          when Prism::LocalVariableReadNode, Prism::LocalVariableTargetNode,
               Prism::BlockLocalVariableNode, Prism::ItLocalVariableReadNode,
               Prism::SourceFileNode, Prism::SourceLineNode, Prism::SourceEncodingNode
            "identifier"
          when Prism::InstanceVariableReadNode, Prism::InstanceVariableTargetNode then "instance_variable"
          when Prism::ClassVariableReadNode, Prism::ClassVariableTargetNode then "class_variable"
          when Prism::GlobalVariableReadNode, Prism::GlobalVariableTargetNode,
               Prism::NumberedReferenceReadNode, Prism::BackReferenceReadNode
            "global_variable"
          when Prism::LocalVariableWriteNode, Prism::InstanceVariableWriteNode,
               Prism::ClassVariableWriteNode, Prism::GlobalVariableWriteNode,
               Prism::ConstantWriteNode, Prism::ConstantPathWriteNode, Prism::MultiWriteNode
            "assignment"
          when Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode,
               Prism::InstanceVariableOperatorWriteNode, Prism::InstanceVariableAndWriteNode, Prism::InstanceVariableOrWriteNode,
               Prism::ClassVariableOperatorWriteNode, Prism::ClassVariableAndWriteNode, Prism::ClassVariableOrWriteNode,
               Prism::GlobalVariableOperatorWriteNode, Prism::GlobalVariableAndWriteNode, Prism::GlobalVariableOrWriteNode,
               Prism::ConstantOperatorWriteNode, Prism::ConstantAndWriteNode, Prism::ConstantOrWriteNode,
               Prism::ConstantPathOperatorWriteNode, Prism::ConstantPathAndWriteNode, Prism::ConstantPathOrWriteNode,
               Prism::CallOperatorWriteNode, Prism::CallAndWriteNode, Prism::CallOrWriteNode,
               Prism::IndexOperatorWriteNode, Prism::IndexAndWriteNode, Prism::IndexOrWriteNode
            "operator_assignment"
          when Prism::MultiTargetNode then "destructured_left_assignment"
          when Prism::CallTargetNode then "call"
          when Prism::IndexTargetNode then "element_reference"
          when Prism::AndNode, Prism::OrNode then "binary"
          when Prism::IfNode then classify_if(@raw)
          when Prism::ElseNode then "else"
          when Prism::UnlessNode then @raw.end_keyword_loc.nil? ? "unless_modifier" : "unless"
          when Prism::WhileNode then @raw.closing_loc.nil? ? "while_modifier" : "while"
          when Prism::UntilNode then @raw.closing_loc.nil? ? "until_modifier" : "until"
          when Prism::CaseNode then "case"
          when Prism::CaseMatchNode then "case_match"
          when Prism::WhenNode then "when"
          when Prism::InNode then "in"
          when Prism::ForNode then "for"
          when Prism::BeginNode then "begin"
          when Prism::RescueNode then "rescue"
          when Prism::RescueModifierNode then "rescue_modifier"
          when Prism::EnsureNode then "ensure"
          when Prism::DefinedNode then "unary"
          when Prism::RangeNode then "range"
          when Prism::AliasMethodNode, Prism::AliasGlobalVariableNode then "alias"
          when Prism::UndefNode then "undef"
          when Prism::IntegerNode then signed_numeric_literal?(@raw) ? "unary" : "integer"
          when Prism::FloatNode then signed_numeric_literal?(@raw) ? "unary" : "float"
          when Prism::RationalNode then "rational"
          when Prism::ImaginaryNode then "complex"
          when Prism::TrueNode then "true"
          when Prism::FalseNode then "false"
          when Prism::NilNode then "nil"
          when Prism::SelfNode then "self"
          when Prism::MissingNode then "ERROR"
          when Prism::ShareableConstantNode then "assignment"
          when Prism::MatchWriteNode, Prism::MatchPredicateNode, Prism::MatchRequiredNode then "binary"
          when Prism::MatchLastLineNode, Prism::InterpolatedMatchLastLineNode then "regex"
          when Prism::PreExecutionNode then "begin_block"
          when Prism::PostExecutionNode then "end_block"
          else
            @raw.class.name.to_s.split("::").last.to_s
          end
        end

        sig { params(node: Prism::CallNode).returns(String) }
        def classify_call(node)
          return "assignment" if node.attribute_write? && node.equal_loc
          return "element_reference" if node.name == :[] && node.call_operator_loc.nil? && node.opening_loc&.slice == "["

          if binary_call?(node)
            return "binary"
          end

          if unary_call?(node)
            return "unary"
          end

          if node.variable_call? && node.receiver.nil? && node.opening_loc.nil? && node.arguments.nil? && node.block.nil?
            return "identifier"
          end

          "call"
        end

        sig { params(node: Prism::CallNode).returns(T::Boolean) }
        def binary_call?(node)
          !!(node.call_operator_loc.nil? &&
            node.opening_loc.nil? &&
            BINARY_OPERATORS.include?(node.name) &&
            !node.receiver.nil? &&
            node.arguments&.arguments&.length == 1)
        end

        sig { params(node: Prism::CallNode).returns(T::Boolean) }
        def unary_call?(node)
          !!(node.call_operator_loc.nil? &&
            UNARY_OPERATORS.include?(node.name) &&
            !node.receiver.nil? &&
            node.arguments.nil? &&
            node.block.nil?)
        end

        sig { params(prism_node: T.untyped).returns(T::Boolean) }
        def signed_numeric_literal?(prism_node)
          return false unless prism_node.is_a?(Prism::IntegerNode) || prism_node.is_a?(Prism::FloatNode)

          first_b = @source.getbyte(prism_node.location.start_offset)
          first_b == 45 || first_b == 43
        end

        sig { params(opening_loc: T.nilable(Prism::Location)).returns(T::Boolean) }
        def single_quoted_opening?(opening_loc)
          return false unless opening_loc

          slice = opening_loc.slice
          slice == "'" || slice == ":'" || slice.start_with?("%q") || slice.start_with?("%w") || slice.start_with?("%i")
        end

        sig { params(start_b: Integer, end_b: Integer).returns(Node) }
        def method_name_node(start_b, end_b)
          slice = @source.byteslice(start_b, end_b - start_b) || ""
          if OPERATOR_METHOD_NAMES.include?(slice)
            make_virtual("operator", start_b, end_b)
          elsif slice.end_with?("=") && slice.bytesize > 1
            inner = make_virtual("identifier", start_b, end_b - 1)
            make_virtual("setter", start_b, end_b, named: [inner], fields: { "name" => inner })
          else
            make_virtual("identifier", start_b, end_b)
          end
        end

        sig { params(node: Prism::Node).returns(Node) }
        def alias_name_node(node)
          if node.is_a?(Prism::SymbolNode) && node.opening_loc.nil?
            loc = node.value_loc || node.location
            slice = loc.slice
            node_type = OPERATOR_METHOD_NAMES.include?(slice) ? "operator" : "identifier"
            make_virtual(node_type, loc.start_offset, loc.end_offset)
          else
            wrap(node)
          end
        end

        sig { params(byte_offset: Integer).returns(T::Boolean) }
        def hex_byte?(byte_offset)
          b = @source.getbyte(byte_offset)
          return false unless b

          (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
        end

        sig { params(byte_offset: Integer).returns(T::Boolean) }
        def octal_byte?(byte_offset)
          b = @source.getbyte(byte_offset)
          !!(b && b >= 48 && b <= 55)
        end

        sig { params(byte_offset: Integer).returns(Integer) }
        def utf8_char_bytes(byte_offset)
          b = @source.getbyte(byte_offset)
          return 1 unless b
          return 1 if b < 0x80
          return 2 if (b & 0xE0) == 0xC0
          return 3 if (b & 0xF0) == 0xE0
          return 4 if (b & 0xF8) == 0xF0

          1
        end

        sig { params(esc_start: Integer, limit_end: Integer).returns(Integer) }
        def escape_sequence_end(esc_start, limit_end)
          return limit_end if esc_start + 1 >= limit_end

          next_b = @source.getbyte(esc_start + 1)
          return limit_end unless next_b

          if next_b == 120 # \xH or \xHH
            pos = esc_start + 2
            pos += 1 if pos < limit_end && hex_byte?(pos)
            pos += 1 if pos < limit_end && hex_byte?(pos)
            return pos
          elsif next_b == 117 # \uHHHH or \u{...}
            if esc_start + 2 < limit_end && @source.getbyte(esc_start + 2) == 123
              pos = esc_start + 3
              while pos < limit_end && @source.getbyte(pos) != 125
                pos += 1
              end
              pos += 1 if pos < limit_end && @source.getbyte(pos) == 125
              return pos
            elsif esc_start + 5 < limit_end &&
                  hex_byte?(esc_start + 2) && hex_byte?(esc_start + 3) &&
                  hex_byte?(esc_start + 4) && hex_byte?(esc_start + 5)
              return esc_start + 6
            end
            return esc_start + 2
          elsif next_b >= 48 && next_b <= 55 # \O, \OO, \OOO
            pos = esc_start + 2
            pos += 1 if pos < limit_end && octal_byte?(pos)
            pos += 1 if pos < limit_end && octal_byte?(pos)
            return pos
          elsif next_b == 13 && esc_start + 2 < limit_end && @source.getbyte(esc_start + 2) == 10
            return esc_start + 3
          end

          [esc_start + 1 + utf8_char_bytes(esc_start + 1), limit_end].min
        end

        sig do
          params(
            target: T::Array[Node],
            content_type: String,
            start_b: Integer,
            end_b: Integer,
            allow_escapes: T::Boolean
          ).void
        end
        def append_content_with_escapes(target, content_type, start_b, end_b, allow_escapes)
          return if end_b <= start_b

          unless allow_escapes
            target << make_virtual(content_type, start_b, end_b)
            return
          end

          chunk_start = start_b
          i = start_b
          while i < end_b
            if @source.getbyte(i) == 92 && i + 1 < end_b
              target << make_virtual(content_type, chunk_start, i) if i > chunk_start
              esc_end = escape_sequence_end(i, end_b)
              target << make_virtual("escape_sequence", i, esc_end)
              i = esc_end
              chunk_start = esc_end
            else
              i += 1
            end
          end
          target << make_virtual(content_type, chunk_start, end_b) if chunk_start < end_b
        end

        sig { params(node: Prism::SymbolNode).returns(String) }
        def classify_symbol(node)
          opening = node.opening_loc
          closing = node.closing_loc
          if opening.nil?
            return "hash_key_symbol" if closing&.slice == ":"

            return "simple_symbol"
          end
          return "string" if closing&.slice&.end_with?(":")
          return "simple_symbol" if opening.slice == ":"

          "delimited_symbol"
        end

        sig { params(node: Prism::ArrayNode).returns(String) }
        def classify_array(node)
          opening = node.opening_loc&.slice
          if opening && (opening.start_with?("%w") || opening.start_with?("%W"))
            "string_array"
          elsif opening && (opening.start_with?("%i") || opening.start_with?("%I"))
            "symbol_array"
          else
            "array"
          end
        end

        sig { params(node: Prism::IfNode).returns(String) }
        def classify_if(node)
          return "conditional" if node.if_keyword_loc.nil?
          return "if_modifier" if node.end_keyword_loc.nil?
          return "elsif" if node.if_keyword_loc.slice == "elsif"

          "if"
        end

        sig { void }
        def ensure_built_children_and_fields
          return if @built_fields

          @built_fields = true
          if @raw.is_a?(VirtualNode)
            @named_children_cache = @raw.named_children_cache || []
            @all_children_cache = @raw.all_children_cache
            @fields_cache = @raw.fields_cache
            return
          end

          if null? || @raw.is_a?(Prism::Comment)
            @named_children_cache = []
            @all_children_cache = []
            @fields_cache = nil
            return
          end

          named = T.let([], T::Array[Node])

          build_for_prism_node(@raw, named)
          attach_container_comments(@raw, named)
          @named_children_cache = named
          maybe_inject_fallback_error
        end

        sig { params(raw: T.untyped, named: T::Array[Node]).void }
        def attach_container_comments(raw, named)
          case raw
          when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode,
               Prism::DefNode, Prism::BlockNode, Prism::IfNode, Prism::UnlessNode,
               Prism::WhileNode, Prism::UntilNode, Prism::CaseNode, Prism::CaseMatchNode,
               Prism::WhenNode, Prism::InNode, Prism::ForNode, Prism::BeginNode,
               Prism::RescueNode, Prism::EnsureNode, Prism::ElseNode,
               Prism::HashNode, Prism::ArrayNode, Prism::LambdaNode, Prism::ParenthesesNode
            attach_unclaimed_comments(named, compute_raw_start(raw), compute_raw_end(raw))
          end
        end

        sig { void }
        def maybe_inject_fallback_error
          owner = @owner
          return unless owner && owner.has_errors? && !owner.has_missing_node?

          marker = owner.fallback_error_node
          return unless marker
          return unless ERROR_CONTAINER_TYPES.include?(type)

          s = start_byte
          e = end_byte
          ms = marker.start_byte
          me = marker.end_byte
          return unless ms >= s && me <= e

          children = T.must(@named_children_cache)
          # Only inject into the deepest ERROR_CONTAINER_TYPES node that encloses the error (or program as fallback)
          child_encloses = children.any? do |child|
            ERROR_CONTAINER_TYPES.include?(child.type) && ms >= child.start_byte && me <= child.end_byte
          end
          return if child_encloses && type != "program"
          return if child_encloses && type == "program"

          children << marker
          children.sort_by!(&:start_byte)
          @all_children_cache = children if @all_children_cache
        end

        sig { params(raw: T.untyped, named: T::Array[Node]).void }
        def build_for_prism_node(raw, named)
          case raw
          when Prism::ProgramNode
            build_program(raw, named)
          when Prism::StatementsNode
            build_statements(raw, named)
          when Prism::ClassNode
            fields_hash = {}
            name_node = wrap(raw.constant_path)
            fields_hash["name"] = name_node
            named << name_node
            if raw.superclass
              sup_start = raw.inheritance_operator_loc ? raw.inheritance_operator_loc.start_offset : raw.superclass.location.start_offset
              sup_inner = wrap(raw.superclass)
              sup_node = make_virtual("superclass", sup_start, sup_inner.end_byte, named: [sup_inner])
              fields_hash["superclass"] = sup_node
              named << sup_node
            end
            if raw.body
              body_node = wrap(raw.body)
              fields_hash["body"] = body_node
              named << body_node
            end
            @fields_cache = fields_hash
          when Prism::ModuleNode
            fields_hash = {}
            name_node = wrap(raw.constant_path)
            fields_hash["name"] = name_node
            named << name_node
            if raw.body
              body_node = wrap(raw.body)
              fields_hash["body"] = body_node
              named << body_node
            end
            @fields_cache = fields_hash
          when Prism::SingletonClassNode
            fields_hash = {}
            expr_node = wrap(raw.expression)
            fields_hash["value"] = expr_node
            named << expr_node
            if raw.body
              body_node = wrap(raw.body)
              fields_hash["body"] = body_node
              named << body_node
            end
            @fields_cache = fields_hash
          when Prism::DefNode
            build_def(raw, named)
          when Prism::ParametersNode
            build_method_parameters(raw, named)
          when Prism::BlockParametersNode
            build_block_parameters(raw, named)
          when Prism::OptionalParameterNode
            name_node = make_virtual("identifier", raw.name_loc.start_offset, raw.name_loc.end_offset)
            val_node = wrap(raw.value)
            named << name_node << val_node
            @fields_cache = { "name" => name_node, "value" => val_node }
          when Prism::OptionalKeywordParameterNode
            name_end = raw.name_loc.slice.end_with?(":") ? raw.name_loc.end_offset - 1 : raw.name_loc.end_offset
            name_node = make_virtual("identifier", raw.name_loc.start_offset, name_end)
            val_node = wrap(raw.value)
            named << name_node << val_node
            @fields_cache = { "name" => name_node, "value" => val_node }
          when Prism::RequiredKeywordParameterNode
            name_end = raw.name_loc.slice.end_with?(":") ? raw.name_loc.end_offset - 1 : raw.name_loc.end_offset
            name_node = make_virtual("identifier", raw.name_loc.start_offset, name_end)
            named << name_node
            @fields_cache = { "name" => name_node }
          when Prism::RestParameterNode, Prism::KeywordRestParameterNode, Prism::BlockParameterNode
            name_node = make_virtual("identifier", raw.name_loc.start_offset, raw.name_loc.end_offset)
            named << name_node
            @fields_cache = { "name" => name_node }
          when Prism::CallNode
            build_call(raw, named)
          when Prism::ArgumentsNode
            build_arguments(raw.arguments, named)
          when Prism::BlockNode
            build_block(raw, named)
          when Prism::BlockArgumentNode
            named << wrap(raw.expression) if raw.expression
          when Prism::LambdaNode
            build_lambda(raw, named)
          when Prism::SuperNode
            build_super(raw, named)
          when Prism::ForwardingSuperNode
            if raw.block
              super_tok = make_virtual("super", raw.location.start_offset, raw.location.start_offset + 5)
              blk_node = wrap(raw.block)
              named << super_tok << blk_node
              @fields_cache = { "method" => super_tok, "block" => blk_node }
            end
          when Prism::YieldNode, Prism::ReturnNode, Prism::BreakNode, Prism::NextNode
            if raw.arguments
              arg_list = build_argument_list_node(raw.arguments, nil)
              named << arg_list
            end
          when Prism::StringNode
            if !heredoc_raw?(raw) && raw.content_loc && raw.content_loc.length.positive?
              allow_esc = !single_quoted_opening?(raw.opening_loc)
              append_content_with_escapes(named, "string_content", raw.content_loc.start_offset, raw.content_loc.end_offset, allow_esc)
            end
          when Prism::InterpolatedStringNode
            build_interpolated_string(raw, named)
          when Prism::XStringNode, Prism::RegularExpressionNode
            if !heredoc_raw?(raw) && raw.content_loc && raw.content_loc.length.positive?
              append_content_with_escapes(named, "string_content", raw.content_loc.start_offset, raw.content_loc.end_offset, true)
            end
          when Prism::InterpolatedXStringNode, Prism::InterpolatedRegularExpressionNode
            unless heredoc_raw?(raw)
              raw.parts.each { |part| append_interpolation_part(named, part, true) }
            end
          when Prism::SymbolNode
            if raw.opening_loc && raw.opening_loc.slice != ":"
              if raw.value_loc && raw.value_loc.length.positive?
                allow_esc = !single_quoted_opening?(raw.opening_loc)
                append_content_with_escapes(named, "string_content", raw.value_loc.start_offset, raw.value_loc.end_offset, allow_esc)
                if named.length == 1 && !raw.closing_loc&.slice&.end_with?(":")
                  @fields_cache = { "name" => T.must(named.first) }
                end
              end
            end
          when Prism::InterpolatedSymbolNode
            allow_esc = !single_quoted_opening?(raw.opening_loc)
            raw.parts.each { |part| append_interpolation_part(named, part, allow_esc) }
          when Prism::EmbeddedStatementsNode
            if raw.statements
              raw.statements.body.each { |stmt| named << wrap(stmt) }
            end
          when Prism::EmbeddedVariableNode
            named << wrap(raw.variable)
          when Prism::ArrayNode
            build_array(raw, named)
          when Prism::HashNode
            raw.elements.each { |el| named << wrap(el) }
          when Prism::AssocNode
            if (raw.operator_loc.nil? || raw.operator_loc.length.zero?) && raw.value.is_a?(Prism::MissingNode)
              named << wrap(raw.key)
            else
              key_node = wrap(raw.key)
              fields_hash = { "key" => key_node }
              named << key_node
              unless raw.value.is_a?(Prism::ImplicitNode)
                val_node = wrap(raw.value)
                fields_hash["value"] = val_node
                named << val_node
              end
              @fields_cache = fields_hash
            end
          when Prism::AssocSplatNode
            named << wrap(raw.value) if raw.value
          when Prism::SplatNode
            named << wrap(raw.expression) if raw.expression
          when Prism::ParenthesesNode
            if raw.body.is_a?(Prism::StatementsNode)
              build_statements(raw.body, named, update_bounds: false)
            end
          when Prism::ConstantPathNode, Prism::ConstantPathTargetNode
            fields_hash = {}
            if raw.parent
              scope_node = wrap(raw.parent)
              fields_hash["scope"] = scope_node
              named << scope_node
            end
            name_node = make_virtual("constant", raw.name_loc.start_offset, raw.name_loc.end_offset)
            fields_hash["name"] = name_node
            named << name_node
            @fields_cache = fields_hash
          when Prism::LocalVariableWriteNode
            build_simple_assignment(raw.name_loc, "identifier", raw.value, named)
          when Prism::InstanceVariableWriteNode
            build_simple_assignment(raw.name_loc, "instance_variable", raw.value, named)
          when Prism::ClassVariableWriteNode
            build_simple_assignment(raw.name_loc, "class_variable", raw.value, named)
          when Prism::GlobalVariableWriteNode
            build_simple_assignment(raw.name_loc, "global_variable", raw.value, named)
          when Prism::ConstantWriteNode
            build_simple_assignment(raw.name_loc, "constant", raw.value, named)
          when Prism::ConstantPathWriteNode
            left_node = wrap(raw.target)
            right_node = wrap(raw.value)
            named << left_node << right_node
            @fields_cache = { "left" => left_node, "right" => right_node }
          when Prism::ShareableConstantNode
            build_for_prism_node(raw.write, named)
          when Prism::MultiWriteNode
            build_multi_write(raw, named)
          when Prism::MultiTargetNode
            raw.lefts.each { |el| named << wrap(el) }
            named << wrap_rest_target(raw.rest) if raw.rest && !raw.rest.is_a?(Prism::ImplicitRestNode)
            raw.rights.each { |el| named << wrap(el) }
          when Prism::CallTargetNode
            recv = wrap(raw.receiver)
            meth = make_virtual("identifier", raw.message_loc.start_offset, raw.message_loc.end_offset)
            named << recv << meth
            @fields_cache = { "receiver" => recv, "method" => meth }
          when Prism::IndexTargetNode
            recv = wrap(raw.receiver)
            named << recv
            raw.arguments&.arguments&.each { |a| named << wrap(a) }
            @fields_cache = { "object" => recv }
          when Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableAndWriteNode, Prism::LocalVariableOrWriteNode
            build_simple_assignment(raw.name_loc, "identifier", raw.value, named)
          when Prism::InstanceVariableOperatorWriteNode, Prism::InstanceVariableAndWriteNode, Prism::InstanceVariableOrWriteNode
            build_simple_assignment(raw.name_loc, "instance_variable", raw.value, named)
          when Prism::ClassVariableOperatorWriteNode, Prism::ClassVariableAndWriteNode, Prism::ClassVariableOrWriteNode
            build_simple_assignment(raw.name_loc, "class_variable", raw.value, named)
          when Prism::GlobalVariableOperatorWriteNode, Prism::GlobalVariableAndWriteNode, Prism::GlobalVariableOrWriteNode
            build_simple_assignment(raw.name_loc, "global_variable", raw.value, named)
          when Prism::ConstantOperatorWriteNode, Prism::ConstantAndWriteNode, Prism::ConstantOrWriteNode
            build_simple_assignment(raw.name_loc, "constant", raw.value, named)
          when Prism::ConstantPathOperatorWriteNode, Prism::ConstantPathAndWriteNode, Prism::ConstantPathOrWriteNode
            left_node = wrap(raw.target)
            right_node = wrap(raw.value)
            named << left_node << right_node
            @fields_cache = { "left" => left_node, "right" => right_node }
          when Prism::CallOperatorWriteNode, Prism::CallAndWriteNode, Prism::CallOrWriteNode
            recv = wrap(raw.receiver)
            meth = make_virtual("identifier", raw.message_loc.start_offset, raw.message_loc.end_offset)
            left_node = make_virtual("call", raw.receiver.location.start_offset, raw.message_loc.end_offset,
              named: [recv, meth], fields: { "receiver" => recv, "method" => meth })
            right_node = wrap(raw.value)
            named << left_node << right_node
            @fields_cache = { "left" => left_node, "right" => right_node }
          when Prism::IndexOperatorWriteNode, Prism::IndexAndWriteNode, Prism::IndexOrWriteNode
            recv = wrap(raw.receiver)
            elem_children = [recv]
            raw.arguments&.arguments&.each { |a| elem_children << wrap(a) }
            end_b = raw.closing_loc ? raw.closing_loc.end_offset : raw.receiver.location.end_offset
            left_node = make_virtual("element_reference", raw.receiver.location.start_offset, end_b,
              named: elem_children, fields: { "object" => recv })
            right_node = wrap(raw.value)
            named << left_node << right_node
            @fields_cache = { "left" => left_node, "right" => right_node }
          when Prism::AndNode, Prism::OrNode
            left_node = wrap(raw.left)
            right_node = wrap(raw.right)
            op_node = make_virtual("operator", raw.operator_loc.start_offset, raw.operator_loc.end_offset)
            named << left_node << right_node
            @all_children_cache = [left_node, op_node, right_node]
            @fields_cache = { "left" => left_node, "right" => right_node }
          when Prism::IfNode
            build_if(raw, named)
          when Prism::ElseNode
            build_statements(raw.statements, named, update_bounds: false) if raw.statements
          when Prism::UnlessNode
            build_unless(raw, named)
          when Prism::WhileNode, Prism::UntilNode
            cond = wrap(raw.predicate)
            fields_hash = { "condition" => cond }
            if raw.closing_loc.nil?
              if raw.statements
                body_node = raw.statements.body.length == 1 ? wrap(raw.statements.body.first) : wrap(raw.statements)
                fields_hash["body"] = body_node
                named << body_node
              end
              named << cond
            else
              named << cond
              if raw.statements
                body_node = make_virtual("do", raw.statements.location.start_offset, raw.statements.location.end_offset,
                  named: statements_children(raw.statements))
                fields_hash["body"] = body_node
                named << body_node
              end
            end
            @fields_cache = fields_hash
          when Prism::CaseNode, Prism::CaseMatchNode
            fields_hash = {}
            if raw.predicate
              val = wrap(raw.predicate)
              fields_hash["value"] = val
              named << val
            end
            raw.conditions.each { |c| named << wrap(c) }
            named << wrap(raw.else_clause) if raw.else_clause
            @fields_cache = fields_hash
          when Prism::WhenNode
            raw.conditions.each do |c|
              c_node = wrap(c)
              named << make_virtual("pattern", c_node.start_byte, c_node.end_byte, named: [c_node])
            end
            if raw.statements
              body_node = make_virtual("then", raw.statements.location.start_offset, raw.statements.location.end_offset,
                named: statements_children(raw.statements))
              named << body_node
              @fields_cache = { "body" => body_node }
            end
          when Prism::InNode
            pat = wrap(raw.pattern)
            named << pat
            fields_hash = { "pattern" => pat }
            if raw.statements
              body_node = make_virtual("then", raw.statements.location.start_offset, raw.statements.location.end_offset,
                named: statements_children(raw.statements))
              fields_hash["body"] = body_node
              named << body_node
            end
            @fields_cache = fields_hash
          when Prism::ForNode
            pat = wrap(raw.index)
            col_inner = wrap(raw.collection)
            col_node = make_virtual("in", col_inner.start_byte, col_inner.end_byte, named: [col_inner])
            fields_hash = { "pattern" => pat, "value" => col_node }
            named << pat << col_node
            if raw.statements
              body_node = make_virtual("do", raw.statements.location.start_offset, raw.statements.location.end_offset,
                named: statements_children(raw.statements))
              fields_hash["body"] = body_node
              named << body_node
            end
            @fields_cache = fields_hash
          when Prism::BeginNode
            build_begin_children(raw, named)
          when Prism::RescueNode
            build_rescue(raw, named)
          when Prism::RescueModifierNode
            body_node = wrap(raw.expression)
            handler_node = wrap(raw.rescue_expression)
            named << body_node << handler_node
            @fields_cache = { "body" => body_node, "handler" => handler_node }
          when Prism::EnsureNode
            build_statements(raw.statements, named, update_bounds: false) if raw.statements
          when Prism::DefinedNode
            val = wrap(raw.value)
            named << val
            @fields_cache = { "operand" => val }
          when Prism::RangeNode, Prism::FlipFlopNode
            if raw.left
              l = wrap(raw.left)
              named << l
            end
            if raw.right
              r = wrap(raw.right)
              named << r
            end
          when Prism::AliasMethodNode
            new_n = alias_name_node(raw.new_name)
            old_n = alias_name_node(raw.old_name)
            named << new_n << old_n
            @fields_cache = { "name" => new_n, "alias" => old_n }
          when Prism::AliasGlobalVariableNode
            new_n = wrap(raw.new_name)
            old_n = wrap(raw.old_name)
            named << new_n << old_n
            @fields_cache = { "name" => new_n, "alias" => old_n }
          when Prism::IntegerNode, Prism::FloatNode
            if signed_numeric_literal?(raw)
              op_type = raw.is_a?(Prism::IntegerNode) ? "integer" : "float"
              operand = make_virtual(op_type, raw.location.start_offset + 1, raw.location.end_offset)
              named << operand
              @fields_cache = { "operand" => operand }
            end
          when Prism::UndefNode
            raw.names.each { |n| named << wrap(n) }
          when Prism::MatchWriteNode
            build_for_prism_node(raw.call, named)
          when Prism::MatchPredicateNode, Prism::MatchRequiredNode
            l = wrap(raw.value)
            r = wrap(raw.pattern)
            named << l << r
            @fields_cache = { "left" => l, "right" => r }
          when Prism::PreExecutionNode, Prism::PostExecutionNode
            build_statements(raw.statements, named, update_bounds: false) if raw.statements
          end
        end

        sig { params(raw: Prism::ProgramNode, named: T::Array[Node]).void }
        def build_program(raw, named)
          build_statements(raw.statements, named, update_bounds: false) if raw.statements
          attach_unclaimed_comments(named, 0, @source.bytesize)
          if named.empty?
            @start_byte_cache = 0
            @end_byte_cache = @source.bytesize
          else
            @start_byte_cache = T.must(named.first).start_byte
            @end_byte_cache = @source.bytesize
          end
        end

        sig { params(named: T::Array[Node], range_start: Integer, range_end: Integer).void }
        def attach_unclaimed_comments(named, range_start, range_end)
          owner = @owner
          return unless owner

          comments = owner.comments
          return if comments.empty?

          idx = comments.bsearch_index { |c| c.location.start_offset >= range_start }
          return unless idx

          added = T.let(false, T::Boolean)
          while idx < comments.length
            comment = T.must(comments[idx])
            cs = comment.location.start_offset
            break if cs >= range_end

            ce = comment.location.end_offset
            if ce <= range_end
              enclosed = named.any? do |child|
                child.start_byte <= cs && ce <= child.end_byte
              end
              unless enclosed
                named << Node.new(comment, @source, owner)
                added = true
              end
            end
            idx += 1
          end
          named.sort_by!(&:start_byte) if added
        end

        sig { params(raw: Prism::StatementsNode, named: T::Array[Node], update_bounds: T::Boolean).void }
        def build_statements(raw, named, update_bounds: true)
          has_heredoc = @source.include?("<<")
          raw.body.each do |stmt|
            named << wrap(stmt)
            if has_heredoc
              collect_statement_heredocs(stmt).each do |heredoc_raw|
                named << build_heredoc_body_node(heredoc_raw)
              end
            end
          end
          attach_unclaimed_comments(named, raw.location.start_offset, raw.location.end_offset)
          return unless update_bounds

          if named.empty?
            @start_byte_cache = raw.location.start_offset
            @end_byte_cache = raw.location.end_offset
          else
            @start_byte_cache = [raw.location.start_offset, T.must(named.first).start_byte].min
            @end_byte_cache = [raw.location.end_offset, T.must(named.map(&:end_byte).max)].max
          end
        end

        sig { params(raw: Prism::StatementsNode).returns(T::Array[Node]) }
        def statements_children(raw)
          list = T.let([], T::Array[Node])
          build_statements(raw, list, update_bounds: false)
          list
        end

        sig { params(prism_node: T.untyped).returns(T::Array[T.untyped]) }
        def collect_statement_heredocs(prism_node)
          found = T.let([], T::Array[T.untyped])
          walk_statement_heredocs(prism_node, found)
          found.sort_by { |n| n.opening_loc.start_offset }
        end

        sig { params(prism_node: T.untyped, found: T::Array[T.untyped]).void }
        def walk_statement_heredocs(prism_node, found)
          return if prism_node.nil?

          if heredoc_raw?(prism_node)
            found << prism_node
          end

          prism_node.compact_child_nodes.each do |child|
            next if child.is_a?(Prism::StatementsNode) ||
                    child.is_a?(Prism::DefNode) ||
                    child.is_a?(Prism::ClassNode) ||
                    child.is_a?(Prism::ModuleNode) ||
                    child.is_a?(Prism::SingletonClassNode) ||
                    child.is_a?(Prism::BlockNode) ||
                    child.is_a?(Prism::LambdaNode)

            walk_statement_heredocs(child, found)
          end
        end

        sig { params(raw: T.untyped).returns(Node) }
        def build_heredoc_body_node(raw)
          closing = raw.closing_loc
          closing_start = closing.start_offset
          closing_end = closing.end_offset
          while closing_end > closing_start && [10, 13].include?(@source.getbyte(closing_end - 1))
            closing_end -= 1
          end
          end_token_start = closing_start
          while end_token_start < closing_end && [32, 9].include?(@source.getbyte(end_token_start))
            end_token_start += 1
          end
          allow_escapes = !raw.opening_loc.slice.include?("'")

          if raw.is_a?(Prism::StringNode) || raw.is_a?(Prism::XStringNode)
            raw_content_start = raw.content_loc ? raw.content_loc.start_offset : closing_start
            body_start = adjust_heredoc_body_start(raw_content_start, raw.opening_loc.end_offset)
            children = T.let([], T::Array[Node])
            if end_token_start > body_start
              append_content_with_escapes(children, "heredoc_content", body_start, end_token_start, allow_escapes)
            elsif end_token_start == body_start
              children << make_virtual("heredoc_content", body_start, end_token_start)
            end
            children << make_virtual("heredoc_end", end_token_start, closing_end)
            make_virtual("heredoc_body", body_start, closing_end, named: children)
          else
            parts = raw.parts
            first_part_start = parts.empty? ? closing_start : parts.first.location.start_offset
            body_start = adjust_heredoc_body_start(first_part_start, raw.opening_loc.end_offset)
            children = T.let([], T::Array[Node])
            pending_start = T.let(nil, T.nilable(Integer))
            pending_end = T.let(nil, T.nilable(Integer))
            parts.each_with_index do |part, idx|
              if part.is_a?(Prism::StringNode)
                ps = idx.zero? ? body_start : part.location.start_offset
                pe = idx == parts.length - 1 ? end_token_start : part.location.end_offset
                if pending_start
                  pending_end = pe
                else
                  pending_start = ps
                  pending_end = pe
                end
              else
                if pending_start && pending_end
                  append_content_with_escapes(children, "heredoc_content", pending_start, pending_end, allow_escapes)
                  pending_start = nil
                  pending_end = nil
                elsif idx.zero? && part.location.start_offset > body_start
                  append_content_with_escapes(children, "heredoc_content", body_start, part.location.start_offset, allow_escapes)
                end
                children << wrap(part)
                if idx == parts.length - 1 && end_token_start > part.location.end_offset
                  append_content_with_escapes(children, "heredoc_content", part.location.end_offset, end_token_start, allow_escapes)
                end
              end
            end
            if pending_start && pending_end
              append_content_with_escapes(children, "heredoc_content", pending_start, pending_end, allow_escapes)
            elsif parts.empty? && end_token_start >= body_start
              if end_token_start > body_start
                append_content_with_escapes(children, "heredoc_content", body_start, end_token_start, allow_escapes)
              else
                children << make_virtual("heredoc_content", body_start, end_token_start)
              end
            end
            children << make_virtual("heredoc_end", end_token_start, closing_end)
            make_virtual("heredoc_body", body_start, closing_end, named: children)
          end
        end

        sig { params(content_start: Integer, opening_end: Integer).returns(Integer) }
        def adjust_heredoc_body_start(content_start, opening_end)
          if content_start > opening_end && @source.getbyte(content_start - 1) == 10
            if content_start - 2 >= opening_end && @source.getbyte(content_start - 2) == 13
              return content_start - 2
            end
            return content_start - 1
          end
          content_start
        end

        sig { params(raw: Prism::DefNode, named: T::Array[Node]).void }
        def build_def(raw, named)
          fields_hash = T.let({}, T::Hash[String, Node])
          if raw.receiver
            recv = wrap(raw.receiver)
            fields_hash["object"] = recv
            named << recv
          end
          name_node = method_name_node(raw.name_loc.start_offset, raw.name_loc.end_offset)
          fields_hash["name"] = name_node
          named << name_node
          if raw.parameters
            params_node = if raw.lparen_loc && raw.rparen_loc
                            param_children = T.let([], T::Array[Node])
                            build_method_parameters(raw.parameters, param_children)
                            make_virtual("method_parameters", raw.lparen_loc.start_offset, raw.rparen_loc.end_offset,
                              named: param_children)
                          else
                            wrap(raw.parameters)
                          end
            fields_hash["parameters"] = params_node
            named << params_node
          end
          if (raw_body = raw.body)
            body_node = if raw.end_keyword_loc.nil? && raw_body.is_a?(Prism::StatementsNode) && raw_body.body.length == 1
                          wrap(raw_body.body.first)
                        elsif raw_body.is_a?(Prism::BeginNode)
                          begin_children = T.let([], T::Array[Node])
                          build_begin_children(raw_body, begin_children)
                          bs = begin_children.empty? ? raw_body.location.start_offset : T.must(begin_children.first).start_byte
                          be = begin_children.empty? ? raw_body.location.end_offset : T.must(begin_children.map(&:end_byte).max)
                          make_virtual("body_statement", bs, be, named: begin_children)
                        else
                          wrap(raw_body)
                        end
            fields_hash["body"] = body_node
            named << body_node
          end
          if raw.end_keyword_loc
            end_tok = make_virtual("end", raw.end_keyword_loc.start_offset, raw.end_keyword_loc.end_offset)
            @all_children_cache = named + [end_tok]
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::ParametersNode, named: T::Array[Node]).void }
        def build_method_parameters(raw, named)
          raw.requireds.each do |param|
            if param.is_a?(Prism::MultiTargetNode)
              named << make_virtual("destructured_parameter", param.location.start_offset, param.location.end_offset,
                named: multi_target_children(param))
            else
              named << wrap(param)
            end
          end
          raw.optionals.each { |param| named << wrap(param) }
          named << wrap(raw.rest) if raw.rest
          raw.posts.each do |param|
            if param.is_a?(Prism::MultiTargetNode)
              named << make_virtual("destructured_parameter", param.location.start_offset, param.location.end_offset,
                named: multi_target_children(param))
            else
              named << wrap(param)
            end
          end
          raw.keywords.each { |param| named << wrap(param) }
          named << wrap(raw.keyword_rest) if raw.keyword_rest
          named << wrap(raw.block) if raw.block
        end

        sig { params(raw: Prism::BlockParametersNode, named: T::Array[Node]).void }
        def build_block_parameters(raw, named)
          if raw.parameters
            build_method_parameters(raw.parameters, named)
          end
          raw.locals.each { |loc| named << wrap(loc) }
        end

        sig { params(raw: Prism::CallNode, named: T::Array[Node]).void }
        def build_call(raw, named)
          if raw.attribute_write? && raw.equal_loc
            build_attribute_write(raw, named)
            return
          end

          if raw.name == :[] && raw.call_operator_loc.nil? && raw.opening_loc&.slice == "["
            recv = wrap(raw.receiver)
            named << recv
            raw.arguments&.arguments&.each { |a| named << wrap(a) }
            @fields_cache = { "object" => recv }
            return
          end

          if binary_call?(raw)
            left_node = wrap(raw.receiver)
            right_node = wrap(raw.arguments.arguments.first)
            op_loc = raw.message_loc
            op_node = if op_loc
                        make_virtual("operator", op_loc.start_offset, op_loc.end_offset)
                      else
                        make_virtual("operator", left_node.end_byte, right_node.start_byte)
                      end
            named << left_node << right_node
            @all_children_cache = [left_node, op_node, right_node]
            @fields_cache = { "left" => left_node, "right" => right_node }
            return
          end

          if unary_call?(raw)
            operand = wrap(raw.receiver)
            named << operand
            @fields_cache = { "operand" => operand }
            return
          end

          if raw.variable_call? && raw.receiver.nil? && raw.opening_loc.nil? && raw.arguments.nil? && raw.block.nil?
            return
          end

          fields_hash = T.let({}, T::Hash[String, Node])
          if raw.receiver
            recv = wrap(raw.receiver)
            fields_hash["receiver"] = recv
            named << recv
          end
          if raw.message_loc
            meth_type = OPERATOR_METHOD_NAMES.include?(raw.message_loc.slice) ? "operator" : "identifier"
            meth = make_virtual(meth_type, raw.message_loc.start_offset, raw.message_loc.end_offset)
            fields_hash["method"] = meth
            named << meth
          end
          block_arg = raw.block.is_a?(Prism::BlockArgumentNode) ? raw.block : nil
          if raw.arguments || raw.opening_loc || block_arg
            arg_list = build_argument_list_node(raw.arguments, block_arg, raw.opening_loc, raw.closing_loc)
            fields_hash["arguments"] = arg_list
            named << arg_list
          end
          if raw.block.is_a?(Prism::BlockNode)
            blk = wrap(raw.block)
            fields_hash["block"] = blk
            named << blk
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::CallNode, named: T::Array[Node]).void }
        def build_attribute_write(raw, named)
          args = raw.arguments&.arguments || []
          rhs = args.last
          left_node = if raw.name == :[]=
                        recv = wrap(raw.receiver)
                        elem_children = [recv]
                        args[0...-1].to_a.each { |a| elem_children << wrap(a) }
                        end_b = raw.closing_loc ? raw.closing_loc.end_offset : recv.end_byte
                        make_virtual("element_reference", recv.start_byte, end_b,
                          named: elem_children, fields: { "object" => recv })
                      else
                        recv = wrap(raw.receiver)
                        meth = raw.message_loc ? make_virtual("identifier", raw.message_loc.start_offset, raw.message_loc.end_offset) : nil
                        c_children = [recv]
                        c_fields = { "receiver" => recv }
                        if meth
                          c_children << meth
                          c_fields["method"] = meth
                        end
                        end_b = raw.message_loc ? raw.message_loc.end_offset : recv.end_byte
                        make_virtual("call", recv.start_byte, end_b, named: c_children, fields: c_fields)
                      end
          named << left_node
          fields_hash = { "left" => left_node }
          if rhs
            right_node = wrap(rhs)
            named << right_node
            fields_hash["right"] = right_node
          end
          @fields_cache = fields_hash
        end

        sig do
          params(
            args_node: T.nilable(Prism::ArgumentsNode),
            block_arg: T.nilable(Prism::BlockArgumentNode),
            opening_loc: T.nilable(Prism::Location),
            closing_loc: T.nilable(Prism::Location)
          ).returns(Node)
        end
        def build_argument_list_node(args_node, block_arg, opening_loc = nil, closing_loc = nil)
          arg_children = T.let([], T::Array[Node])
          build_arguments(args_node.arguments, arg_children) if args_node
          arg_children << wrap(block_arg) if block_arg
          start_b = if opening_loc
                      opening_loc.start_offset
                    elsif args_node
                      args_node.location.start_offset
                    elsif block_arg
                      block_arg.location.start_offset
                    else
                      0
                    end
          end_b = if closing_loc
                    closing_loc.end_offset
                  elsif block_arg
                    block_arg.location.end_offset
                  elsif args_node
                    args_node.location.end_offset
                  else
                    start_b
                  end
          make_virtual("argument_list", start_b, end_b, named: arg_children)
        end

        sig { params(args: T::Array[Prism::Node], named: T::Array[Node]).void }
        def build_arguments(args, named)
          args.each do |arg|
            if arg.is_a?(Prism::KeywordHashNode)
              arg.elements.each { |el| named << wrap(el) }
            else
              named << wrap(arg)
            end
          end
        end

        sig { params(raw: Prism::BlockNode, named: T::Array[Node]).void }
        def build_block(raw, named)
          fields_hash = T.let({}, T::Hash[String, Node])
          if raw.parameters.is_a?(Prism::BlockParametersNode)
            params = wrap(raw.parameters)
            fields_hash["parameters"] = params
            named << params
          end
          if (raw_body = raw.body)
            body_type = raw.opening_loc.slice == "do" ? "body_statement" : "block_body"
            body_node = if raw_body.is_a?(Prism::StatementsNode)
                          children = statements_children(raw_body)
                          bs = children.empty? ? raw_body.location.start_offset : T.must(children.first).start_byte
                          be = children.empty? ? raw_body.location.end_offset : T.must(children.map(&:end_byte).max)
                          make_virtual(body_type, bs, be, named: children)
                        elsif raw_body.is_a?(Prism::BeginNode)
                          children = T.let([], T::Array[Node])
                          build_begin_children(raw_body, children)
                          bs = children.empty? ? raw_body.location.start_offset : T.must(children.first).start_byte
                          be = children.empty? ? raw_body.location.end_offset : T.must(children.map(&:end_byte).max)
                          make_virtual(body_type, bs, be, named: children)
                        else
                          wrap(raw_body)
                        end
            fields_hash["body"] = body_node
            named << body_node
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::LambdaNode, named: T::Array[Node]).void }
        def build_lambda(raw, named)
          fields_hash = T.let({}, T::Hash[String, Node])
          if raw.parameters.is_a?(Prism::BlockParametersNode)
            params_children = T.let([], T::Array[Node])
            build_block_parameters(raw.parameters, params_children)
            params = make_virtual("lambda_parameters", raw.parameters.location.start_offset, raw.parameters.location.end_offset,
              named: params_children)
            fields_hash["parameters"] = params
            named << params
          end
          if (raw_body = raw.body)
            body_children = raw_body.is_a?(Prism::StatementsNode) ? statements_children(raw_body) : [wrap(raw_body)]
            bs = raw_body.location.start_offset
            be = raw_body.location.end_offset
            blk_s = raw.opening_loc ? raw.opening_loc.start_offset : bs
            blk_e = raw.closing_loc ? raw.closing_loc.end_offset : be
            block_body = make_virtual("block_body", bs, be, named: body_children)
            block_node = make_virtual("block", blk_s, blk_e, named: [block_body], fields: { "body" => block_body })
            fields_hash["body"] = block_node
            named << block_node
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::SuperNode, named: T::Array[Node]).void }
        def build_super(raw, named)
          super_tok = make_virtual("super", raw.keyword_loc.start_offset, raw.keyword_loc.end_offset)
          fields_hash = { "method" => super_tok }
          named << super_tok
          block_arg = raw.block.is_a?(Prism::BlockArgumentNode) ? raw.block : nil
          arg_list = build_argument_list_node(raw.arguments, block_arg, raw.lparen_loc, raw.rparen_loc)
          fields_hash["arguments"] = arg_list
          named << arg_list
          if raw.block.is_a?(Prism::BlockNode)
            blk = wrap(raw.block)
            fields_hash["block"] = blk
            named << blk
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::InterpolatedStringNode, named: T::Array[Node]).void }
        def build_interpolated_string(raw, named)
          return if heredoc_raw?(raw)

          allow_esc = !single_quoted_opening?(raw.opening_loc)
          raw.parts.each do |part|
            if raw.opening_loc.nil? && raw.closing_loc.nil?
              named << wrap(part)
            else
              append_interpolation_part(named, part, allow_esc)
            end
          end
        end

        sig { params(target: T::Array[Node], part: Prism::Node, allow_escapes: T::Boolean).void }
        def append_interpolation_part(target, part, allow_escapes)
          if part.is_a?(Prism::StringNode)
            append_content_with_escapes(target, "string_content", part.location.start_offset, part.location.end_offset, allow_escapes)
          else
            target << wrap(part)
          end
        end

        sig { params(raw: Prism::ArrayNode, named: T::Array[Node]).void }
        def build_array(raw, named)
          opening = raw.opening_loc&.slice
          if opening && (opening.start_with?("%w") || opening.start_with?("%W"))
            allow_esc = opening.start_with?("%W")
            raw.elements.each do |el|
              children = T.let([], T::Array[Node])
              if el.is_a?(Prism::StringNode)
                append_content_with_escapes(children, "string_content", el.location.start_offset, el.location.end_offset, allow_esc)
              elsif el.is_a?(Prism::InterpolatedStringNode)
                el.parts.each { |p| append_interpolation_part(children, p, allow_esc) }
              else
                children << wrap(el)
              end
              named << make_virtual("bare_string", el.location.start_offset, el.location.end_offset, named: children)
            end
          elsif opening && (opening.start_with?("%i") || opening.start_with?("%I"))
            allow_esc = opening.start_with?("%I")
            raw.elements.each do |el|
              children = T.let([], T::Array[Node])
              if el.is_a?(Prism::SymbolNode)
                append_content_with_escapes(children, "string_content", el.location.start_offset, el.location.end_offset, allow_esc)
              elsif el.is_a?(Prism::InterpolatedSymbolNode)
                el.parts.each { |p| append_interpolation_part(children, p, allow_esc) }
              else
                children << wrap(el)
              end
              named << make_virtual("bare_symbol", el.location.start_offset, el.location.end_offset, named: children)
            end
          else
            raw.elements.each { |el| named << wrap(el) }
          end
        end

        sig { params(name_loc: Prism::Location, target_type: String, value_node: Prism::Node, named: T::Array[Node]).void }
        def build_simple_assignment(name_loc, target_type, value_node, named)
          left_node = make_virtual(target_type, name_loc.start_offset, name_loc.end_offset)
          right_node = wrap(value_node)
          named << left_node << right_node
          @fields_cache = { "left" => left_node, "right" => right_node }
        end

        sig { params(raw: Prism::MultiWriteNode, named: T::Array[Node]).void }
        def build_multi_write(raw, named)
          lhs_items = T.let([], T::Array[Node])
          raw.lefts.each { |el| lhs_items << wrap(el) }
          lhs_items << wrap_rest_target(raw.rest) if raw.rest && !raw.rest.is_a?(Prism::ImplicitRestNode)
          raw.rights.each { |el| lhs_items << wrap(el) }

          left_node = if raw.lparen_loc && raw.rparen_loc
                        inner = make_virtual("destructured_left_assignment", raw.lparen_loc.start_offset, raw.rparen_loc.end_offset,
                          named: lhs_items)
                        make_virtual("left_assignment_list", inner.start_byte, inner.end_byte, named: [inner])
                      else
                        ls = lhs_items.empty? ? raw.location.start_offset : T.must(lhs_items.first).start_byte
                        le = if raw.rest.is_a?(Prism::ImplicitRestNode)
                               raw.rest.location.end_offset
                             elsif lhs_items.empty?
                               raw.location.start_offset
                             else
                               T.must(lhs_items.last).end_byte
                             end
                        make_virtual("left_assignment_list", ls, le, named: lhs_items)
                      end

          right_node = if raw.value.is_a?(Prism::ArrayNode) && raw.value.opening_loc.nil?
                         rhs_items = raw.value.elements.map { |el| wrap(el) }
                         make_virtual("right_assignment_list", raw.value.location.start_offset, raw.value.location.end_offset,
                           named: rhs_items)
                       else
                         wrap(raw.value)
                       end
          named << left_node << right_node
          @fields_cache = { "left" => left_node, "right" => right_node }
        end

        sig { params(param: Prism::MultiTargetNode).returns(T::Array[Node]) }
        def multi_target_children(param)
          items = T.let([], T::Array[Node])
          param.lefts.each { |el| items << wrap(el) }
          items << wrap_rest_target(param.rest) if param.rest && !param.rest.is_a?(Prism::ImplicitRestNode)
          param.rights.each { |el| items << wrap(el) }
          items
        end

        sig { params(rest_node: Prism::Node).returns(Node) }
        def wrap_rest_target(rest_node)
          if rest_node.is_a?(Prism::SplatNode)
            inner = rest_node.expression ? [wrap(rest_node.expression)] : []
            make_virtual("rest_assignment", rest_node.location.start_offset, rest_node.location.end_offset, named: inner)
          else
            wrap(rest_node)
          end
        end

        sig { params(raw: Prism::IfNode, named: T::Array[Node]).void }
        def build_if(raw, named)
          cond = wrap(raw.predicate)
          fields_hash = { "condition" => cond }
          if raw.if_keyword_loc.nil?
            # Ternary
            named << cond
            if raw.statements
              cons = raw.statements.body.length == 1 ? wrap(raw.statements.body.first) : wrap(raw.statements)
              fields_hash["consequence"] = cons
              named << cons
            end
            if raw.subsequent
              sub = raw.subsequent
              alt = if sub.is_a?(Prism::ElseNode) && (sub_stmts = sub.statements)
                      sub_stmts.body.length == 1 ? wrap(sub_stmts.body.first) : wrap(sub_stmts)
                    else
                      wrap(sub)
                    end
              fields_hash["alternative"] = alt
              named << alt
            end
          elsif raw.end_keyword_loc.nil?
            # Modifier: `a if b`
            if raw.statements
              body_node = raw.statements.body.length == 1 ? wrap(raw.statements.body.first) : wrap(raw.statements)
              fields_hash["body"] = body_node
              named << body_node
            end
            named << cond
          else
            named << cond
            if raw.statements
              cons = make_virtual("then", raw.statements.location.start_offset, raw.statements.location.end_offset,
                named: statements_children(raw.statements))
              fields_hash["consequence"] = cons
              named << cons
            end
            if raw.subsequent
              alt = wrap(raw.subsequent)
              fields_hash["alternative"] = alt
              named << alt
            end
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::UnlessNode, named: T::Array[Node]).void }
        def build_unless(raw, named)
          cond = wrap(raw.predicate)
          fields_hash = { "condition" => cond }
          if raw.end_keyword_loc.nil?
            if raw.statements
              body_node = raw.statements.body.length == 1 ? wrap(raw.statements.body.first) : wrap(raw.statements)
              fields_hash["body"] = body_node
              named << body_node
            end
            named << cond
          else
            named << cond
            if raw.statements
              cons = make_virtual("then", raw.statements.location.start_offset, raw.statements.location.end_offset,
                named: statements_children(raw.statements))
              fields_hash["consequence"] = cons
              named << cons
            end
            if raw.else_clause
              alt = wrap(raw.else_clause)
              fields_hash["alternative"] = alt
              named << alt
            end
          end
          @fields_cache = fields_hash
        end

        sig { params(raw: Prism::BeginNode, named: T::Array[Node]).void }
        def build_begin_children(raw, named)
          if raw.statements
            build_statements(raw.statements, named, update_bounds: false)
          end
          if raw.rescue_clause
            r = raw.rescue_clause
            while r
              named << wrap(r)
              r = r.subsequent
            end
          end
          named << wrap(raw.else_clause) if raw.else_clause
          named << wrap(raw.ensure_clause) if raw.ensure_clause
        end

        sig { params(raw: Prism::RescueNode, named: T::Array[Node]).void }
        def build_rescue(raw, named)
          fields_hash = T.let({}, T::Hash[String, Node])
          unless raw.exceptions.empty?
            ex_nodes = T.let(raw.exceptions.map { |ex| wrap(ex) }, T::Array[Node])
            ex_group = make_virtual("exceptions", T.must(ex_nodes.first).start_byte, T.must(ex_nodes.last).end_byte,
              named: ex_nodes)
            named << ex_group
            fields_hash["exceptions"] = ex_group
          end
          if raw.reference
            ref_node = wrap(raw.reference)
            ev_start = raw.operator_loc ? raw.operator_loc.start_offset : ref_node.start_byte
            ev_node = make_virtual("exception_variable", ev_start, ref_node.end_byte, named: [ref_node])
            named << ev_node
            fields_hash["variable"] = ev_node
          end
          if raw.statements
            body_node = make_virtual("then", raw.statements.location.start_offset, raw.statements.location.end_offset,
              named: statements_children(raw.statements))
            named << body_node
            fields_hash["body"] = body_node
          end
          @fields_cache = fields_hash unless fields_hash.empty?
        end
      end

      class Tree
        extend T::Sig

        sig { params(source: String).returns(T::Array[Integer]) }
        def self.build_line_starts(source)
          starts = T.let([0], T::Array[Integer])
          idx = 0
          len = source.bytesize
          while idx < len
            next_nl = source.byteindex("\n", idx)
            break unless next_nl

            starts << (next_nl + 1)
            idx = next_nl + 1
          end
          starts
        end

        sig { params(line_starts: T::Array[Integer], source_bytesize: Integer, byte_offset: Integer).returns(Point) }
        def self.compute_point(line_starts, source_bytesize, byte_offset)
          clamped = byte_offset.clamp(0, source_bytesize)
          upper = line_starts.bsearch_index { |start| start > clamped }
          row = upper ? upper - 1 : line_starts.length - 1
          col = clamped - T.must(line_starts[row])
          Point.new(row, col)
        end

        sig { params(prism_result: Prism::ParseResult, source: String).void }
        def initialize(prism_result, source)
          @prism_result = T.let(prism_result, Prism::ParseResult)
          @source = T.let(source, String)
          @closed = T.let(false, T::Boolean)
          @line_starts = T.let(nil, T.nilable(T::Array[Integer]))
          @missing_ranges_cache = T.let(nil, T.nilable(T::Array[[Integer, Integer]]))
          @fallback_error_cache = T.let(nil, T.nilable(Node))
          @fallback_error_computed = T.let(false, T::Boolean)
        end

        sig { returns(Node) }
        def root_node
          Node.new(@prism_result.value, @source, self)
        end

        sig { returns(T.untyped) }
        def prism_result
          @prism_result
        end

        sig { params(byte_offset: Integer).returns(Point) }
        def point_at(byte_offset)
          line_starts = (@line_starts ||= self.class.build_line_starts(@source))
          self.class.compute_point(line_starts, @source.bytesize, byte_offset)
        end

        sig { returns(T::Boolean) }
        def has_errors?
          !@prism_result.errors.empty?
        end

        sig { returns(T::Array[Prism::ParseError]) }
        def errors
          @prism_result.errors
        end

        sig { returns(T::Array[Prism::Comment]) }
        def comments
          @prism_result.comments
        end

        sig { returns(T::Boolean) }
        def has_missing_node?
          !missing_ranges.empty?
        end

        sig { returns(T::Array[[Integer, Integer]]) }
        def missing_ranges
          @missing_ranges_cache ||= begin
            ranges = T.let([], T::Array[[Integer, Integer]])
            if has_errors?
              collect_missing_ranges(@prism_result.value, ranges)
            end
            ranges
          end
        end

        sig { returns(T.nilable(Node)) }
        def fallback_error_node
          return @fallback_error_cache if @fallback_error_computed

          @fallback_error_computed = true
          return nil unless has_errors? && !has_missing_node?

          first_err = @prism_result.errors.first
          return nil unless first_err

          v = VirtualNode.new("ERROR", first_err.location.start_offset, first_err.location.end_offset,
            is_missing: false, has_err: true)
          v.named_children_cache = []
          v.all_children_cache = []
          @fallback_error_cache = Node.new(v, @source, self)
        end

        sig { void }
        def close
          @closed = true
          T.unsafe(@prism_result).close if RUBY_ENGINE == "spinel"
        end

        sig { void }
        def finalize
          close
        end

        private

        sig { params(node: Prism::Node, ranges: T::Array[[Integer, Integer]]).void }
        def collect_missing_ranges(node, ranges)
          if node.is_a?(Prism::MissingNode)
            ranges << [node.location.start_offset, node.location.end_offset]
          end
          node.compact_child_nodes.each { |child| collect_missing_ranges(child, ranges) }
        end
      end

      class RubyParser
        extend T::Sig

        class << self
          extend T::Sig

          sig { returns(T.nilable(T.proc.params(source: String).void)) }
          attr_accessor :on_parse
        end

        sig { returns(T.nilable(T.proc.params(source: String).void)) }
        attr_accessor :on_parse

        sig { void }
        def initialize
          @closed = T.let(false, T::Boolean)
        end

        sig { params(source: String).returns(Tree) }
        def parse(source)
          @on_parse&.call(source)
          self.class.on_parse&.call(source)
          result = Prism.parse(source)
          Tree.new(result, source)
        end

        sig { void }
        def close
          @closed = true
        end

        sig { void }
        def finalize
          close
        end
      end
    end
  end
end
