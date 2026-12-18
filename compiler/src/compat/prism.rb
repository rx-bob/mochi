# typed: ignore
# frozen_string_literal: true

# Prism parser shim targeting Spinel native builds (`spinel/prism_bridge.c`).
# On CRuby, delegates to CRuby's built-in `prism` library outside `src/compat`.
if RUBY_ENGINE != "spinel"
  compat_dir = File.realpath(__dir__.to_s)
  loaded = false
  $LOAD_PATH.each do |entry|
    entry_str = entry.to_s
    next unless File.directory?(entry_str)

    dir = File.realpath(entry_str)
    next if dir == compat_dir

    candidate = File.join(dir, "prism.rb")
    if File.file?(candidate)
      require(candidate)
      loaded = true
      break
    end
  end
  raise LoadError, "cannot load such file -- prism" unless loaded
else
  module Prism
    module Bridge
      LOC_OPENING = 1
      LOC_CLOSING = 2
      LOC_OPERATOR = 3
      LOC_MESSAGE = 4
      LOC_NAME = 5
      LOC_CONTENT = 6
      LOC_VALUE = 7
      LOC_EQUAL = 8
      LOC_CALL_OPERATOR = 9
      LOC_INHERITANCE_OPERATOR = 10
      LOC_IF_KEYWORD = 11
      LOC_END_KEYWORD = 12
      LOC_KEYWORD = 13
      LOC_LPAREN = 14
      LOC_RPAREN = 15

      FIELD_STATEMENTS = 1
      FIELD_BODY = 2
      FIELD_RECEIVER = 3
      FIELD_SUPERCLASS = 4
      FIELD_CONSTANT_PATH = 5
      FIELD_EXPRESSION = 6
      FIELD_PARAMETERS = 7
      FIELD_ARGUMENTS = 8
      FIELD_BLOCK = 9
      FIELD_VALUE = 10
      FIELD_KEY = 11
      FIELD_PARENT = 12
      FIELD_TARGET = 13
      FIELD_WRITE = 14
      FIELD_LEFT = 15
      FIELD_RIGHT = 16
      FIELD_PREDICATE = 17
      FIELD_SUBSEQUENT = 18
      FIELD_ELSE_CLAUSE = 19
      FIELD_RESCUE_CLAUSE = 20
      FIELD_ENSURE_CLAUSE = 21
      FIELD_REFERENCE = 22
      FIELD_INDEX = 23
      FIELD_COLLECTION = 24
      FIELD_PATTERN = 25
      FIELD_RESCUE_EXPRESSION = 26
      FIELD_NEW_NAME = 27
      FIELD_OLD_NAME = 28
      FIELD_CALL = 29
      FIELD_REST = 30
      FIELD_KEYWORD_REST = 31
      FIELD_VARIABLE = 32

      LIST_BODY = 1
      LIST_ARGUMENTS = 2
      LIST_PARTS = 3
      LIST_ELEMENTS = 4
      LIST_LEFTS = 5
      LIST_RIGHTS = 6
      LIST_REQUIREDS = 7
      LIST_OPTIONALS = 8
      LIST_POSTS = 9
      LIST_KEYWORDS = 10
      LIST_LOCALS = 11
      LIST_CONDITIONS = 12
      LIST_EXCEPTIONS = 13
      LIST_NAMES = 14

      ffi_func :mochi_prism_parse, [:binstr, :size_t], :ptr
      ffi_func :mochi_prism_tree_free, [:ptr], :void
      ffi_func :mochi_prism_root, [:ptr], :ptr
      ffi_func :mochi_prism_error_count, [:ptr], :int
      ffi_func :mochi_prism_error_start_offset, [:ptr, :int], :int
      ffi_func :mochi_prism_error_end_offset, [:ptr, :int], :int
      ffi_func :mochi_prism_error_message, [:ptr, :int], :str
      ffi_func :mochi_prism_comment_count, [:ptr], :int
      ffi_func :mochi_prism_comment_start_offset, [:ptr, :int], :int
      ffi_func :mochi_prism_comment_end_offset, [:ptr, :int], :int
      ffi_func :mochi_prism_node_type_name, [:ptr], :str
      ffi_func :mochi_prism_node_start_offset, [:ptr, :ptr], :int
      ffi_func :mochi_prism_node_end_offset, [:ptr, :ptr], :int
      ffi_func :mochi_prism_node_child_count, [:ptr], :int
      ffi_func :mochi_prism_node_child_at, [:ptr, :int], :ptr
      ffi_func :mochi_prism_call_is_attribute_write, [:ptr], :int
      ffi_func :mochi_prism_call_is_variable_call, [:ptr], :int
      ffi_func :mochi_prism_call_is_safe_navigation, [:ptr], :int
      ffi_func :mochi_prism_node_name, [:ptr, :ptr], :str
      ffi_func :mochi_prism_loc_present, [:ptr, :int], :int
      ffi_func :mochi_prism_loc_start, [:ptr, :ptr, :int], :int
      ffi_func :mochi_prism_loc_end, [:ptr, :ptr, :int], :int
      ffi_func :mochi_prism_node_field, [:ptr, :int], :ptr
      ffi_func :mochi_prism_node_list_len, [:ptr, :int], :int
      ffi_func :mochi_prism_node_list_at, [:ptr, :int, :int], :ptr

      def self.wrap_node(tree_ptr, node_ptr, source)
        case Bridge.mochi_prism_node_type_name(node_ptr)
        when "PM_ALIAS_GLOBAL_VARIABLE_NODE" then AliasGlobalVariableNode.new(tree_ptr, node_ptr, source)
        when "PM_ALIAS_METHOD_NODE" then AliasMethodNode.new(tree_ptr, node_ptr, source)
        when "PM_ALTERNATION_PATTERN_NODE" then AlternationPatternNode.new(tree_ptr, node_ptr, source)
        when "PM_AND_NODE" then AndNode.new(tree_ptr, node_ptr, source)
        when "PM_ARGUMENTS_NODE" then ArgumentsNode.new(tree_ptr, node_ptr, source)
        when "PM_ARRAY_NODE" then ArrayNode.new(tree_ptr, node_ptr, source)
        when "PM_ARRAY_PATTERN_NODE" then ArrayPatternNode.new(tree_ptr, node_ptr, source)
        when "PM_ASSOC_NODE" then AssocNode.new(tree_ptr, node_ptr, source)
        when "PM_ASSOC_SPLAT_NODE" then AssocSplatNode.new(tree_ptr, node_ptr, source)
        when "PM_BACK_REFERENCE_READ_NODE" then BackReferenceReadNode.new(tree_ptr, node_ptr, source)
        when "PM_BEGIN_NODE" then BeginNode.new(tree_ptr, node_ptr, source)
        when "PM_BLOCK_ARGUMENT_NODE" then BlockArgumentNode.new(tree_ptr, node_ptr, source)
        when "PM_BLOCK_LOCAL_VARIABLE_NODE" then BlockLocalVariableNode.new(tree_ptr, node_ptr, source)
        when "PM_BLOCK_NODE" then BlockNode.new(tree_ptr, node_ptr, source)
        when "PM_BLOCK_PARAMETERS_NODE" then BlockParametersNode.new(tree_ptr, node_ptr, source)
        when "PM_BLOCK_PARAMETER_NODE" then BlockParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_BREAK_NODE" then BreakNode.new(tree_ptr, node_ptr, source)
        when "PM_CALL_AND_WRITE_NODE" then CallAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CALL_NODE" then CallNode.new(tree_ptr, node_ptr, source)
        when "PM_CALL_OPERATOR_WRITE_NODE" then CallOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CALL_OR_WRITE_NODE" then CallOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CALL_TARGET_NODE" then CallTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_CAPTURE_PATTERN_NODE" then CapturePatternNode.new(tree_ptr, node_ptr, source)
        when "PM_CASE_MATCH_NODE" then CaseMatchNode.new(tree_ptr, node_ptr, source)
        when "PM_CASE_NODE" then CaseNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_NODE" then ClassNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_AND_WRITE_NODE" then ClassVariableAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_OPERATOR_WRITE_NODE" then ClassVariableOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_OR_WRITE_NODE" then ClassVariableOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_READ_NODE" then ClassVariableReadNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_TARGET_NODE" then ClassVariableTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_CLASS_VARIABLE_WRITE_NODE" then ClassVariableWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_AND_WRITE_NODE" then ConstantAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_OPERATOR_WRITE_NODE" then ConstantOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_OR_WRITE_NODE" then ConstantOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_AND_WRITE_NODE" then ConstantPathAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_NODE" then ConstantPathNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_OPERATOR_WRITE_NODE" then ConstantPathOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_OR_WRITE_NODE" then ConstantPathOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_TARGET_NODE" then ConstantPathTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_PATH_WRITE_NODE" then ConstantPathWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_READ_NODE" then ConstantReadNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_TARGET_NODE" then ConstantTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_CONSTANT_WRITE_NODE" then ConstantWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_DEFINED_NODE" then DefinedNode.new(tree_ptr, node_ptr, source)
        when "PM_DEF_NODE" then DefNode.new(tree_ptr, node_ptr, source)
        when "PM_ELSE_NODE" then ElseNode.new(tree_ptr, node_ptr, source)
        when "PM_EMBEDDED_STATEMENTS_NODE" then EmbeddedStatementsNode.new(tree_ptr, node_ptr, source)
        when "PM_EMBEDDED_VARIABLE_NODE" then EmbeddedVariableNode.new(tree_ptr, node_ptr, source)
        when "PM_ENSURE_NODE" then EnsureNode.new(tree_ptr, node_ptr, source)
        when "PM_FALSE_NODE" then FalseNode.new(tree_ptr, node_ptr, source)
        when "PM_FIND_PATTERN_NODE" then FindPatternNode.new(tree_ptr, node_ptr, source)
        when "PM_FLIP_FLOP_NODE" then FlipFlopNode.new(tree_ptr, node_ptr, source)
        when "PM_FLOAT_NODE" then FloatNode.new(tree_ptr, node_ptr, source)
        when "PM_FORWARDING_ARGUMENTS_NODE" then ForwardingArgumentsNode.new(tree_ptr, node_ptr, source)
        when "PM_FORWARDING_PARAMETER_NODE" then ForwardingParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_FORWARDING_SUPER_NODE" then ForwardingSuperNode.new(tree_ptr, node_ptr, source)
        when "PM_FOR_NODE" then ForNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_AND_WRITE_NODE" then GlobalVariableAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_OPERATOR_WRITE_NODE" then GlobalVariableOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_OR_WRITE_NODE" then GlobalVariableOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_READ_NODE" then GlobalVariableReadNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_TARGET_NODE" then GlobalVariableTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_GLOBAL_VARIABLE_WRITE_NODE" then GlobalVariableWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_HASH_NODE" then HashNode.new(tree_ptr, node_ptr, source)
        when "PM_HASH_PATTERN_NODE" then HashPatternNode.new(tree_ptr, node_ptr, source)
        when "PM_IF_NODE" then IfNode.new(tree_ptr, node_ptr, source)
        when "PM_IMAGINARY_NODE" then ImaginaryNode.new(tree_ptr, node_ptr, source)
        when "PM_IMPLICIT_NODE" then ImplicitNode.new(tree_ptr, node_ptr, source)
        when "PM_IMPLICIT_REST_NODE" then ImplicitRestNode.new(tree_ptr, node_ptr, source)
        when "PM_INDEX_AND_WRITE_NODE" then IndexAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INDEX_OPERATOR_WRITE_NODE" then IndexOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INDEX_OR_WRITE_NODE" then IndexOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INDEX_TARGET_NODE" then IndexTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_AND_WRITE_NODE" then InstanceVariableAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_OPERATOR_WRITE_NODE" then InstanceVariableOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_OR_WRITE_NODE" then InstanceVariableOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_READ_NODE" then InstanceVariableReadNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_TARGET_NODE" then InstanceVariableTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_INSTANCE_VARIABLE_WRITE_NODE" then InstanceVariableWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_INTEGER_NODE" then IntegerNode.new(tree_ptr, node_ptr, source)
        when "PM_INTERPOLATED_MATCH_LAST_LINE_NODE" then InterpolatedMatchLastLineNode.new(tree_ptr, node_ptr, source)
        when "PM_INTERPOLATED_REGULAR_EXPRESSION_NODE" then InterpolatedRegularExpressionNode.new(tree_ptr, node_ptr, source)
        when "PM_INTERPOLATED_STRING_NODE" then InterpolatedStringNode.new(tree_ptr, node_ptr, source)
        when "PM_INTERPOLATED_SYMBOL_NODE" then InterpolatedSymbolNode.new(tree_ptr, node_ptr, source)
        when "PM_INTERPOLATED_X_STRING_NODE" then InterpolatedXStringNode.new(tree_ptr, node_ptr, source)
        when "PM_IN_NODE" then InNode.new(tree_ptr, node_ptr, source)
        when "PM_IT_LOCAL_VARIABLE_READ_NODE" then ItLocalVariableReadNode.new(tree_ptr, node_ptr, source)
        when "PM_IT_PARAMETERS_NODE" then ItParametersNode.new(tree_ptr, node_ptr, source)
        when "PM_KEYWORD_HASH_NODE" then KeywordHashNode.new(tree_ptr, node_ptr, source)
        when "PM_KEYWORD_REST_PARAMETER_NODE" then KeywordRestParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_LAMBDA_NODE" then LambdaNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_AND_WRITE_NODE" then LocalVariableAndWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_OPERATOR_WRITE_NODE" then LocalVariableOperatorWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_OR_WRITE_NODE" then LocalVariableOrWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_READ_NODE" then LocalVariableReadNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_TARGET_NODE" then LocalVariableTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_LOCAL_VARIABLE_WRITE_NODE" then LocalVariableWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_MATCH_LAST_LINE_NODE" then MatchLastLineNode.new(tree_ptr, node_ptr, source)
        when "PM_MATCH_PREDICATE_NODE" then MatchPredicateNode.new(tree_ptr, node_ptr, source)
        when "PM_MATCH_REQUIRED_NODE" then MatchRequiredNode.new(tree_ptr, node_ptr, source)
        when "PM_MATCH_WRITE_NODE" then MatchWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_MISSING_NODE" then MissingNode.new(tree_ptr, node_ptr, source)
        when "PM_MODULE_NODE" then ModuleNode.new(tree_ptr, node_ptr, source)
        when "PM_MULTI_TARGET_NODE" then MultiTargetNode.new(tree_ptr, node_ptr, source)
        when "PM_MULTI_WRITE_NODE" then MultiWriteNode.new(tree_ptr, node_ptr, source)
        when "PM_NEXT_NODE" then NextNode.new(tree_ptr, node_ptr, source)
        when "PM_NIL_NODE" then NilNode.new(tree_ptr, node_ptr, source)
        when "PM_NO_KEYWORDS_PARAMETER_NODE" then NoKeywordsParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_NUMBERED_PARAMETERS_NODE" then NumberedParametersNode.new(tree_ptr, node_ptr, source)
        when "PM_NUMBERED_REFERENCE_READ_NODE" then NumberedReferenceReadNode.new(tree_ptr, node_ptr, source)
        when "PM_OPTIONAL_KEYWORD_PARAMETER_NODE" then OptionalKeywordParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_OPTIONAL_PARAMETER_NODE" then OptionalParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_OR_NODE" then OrNode.new(tree_ptr, node_ptr, source)
        when "PM_PARAMETERS_NODE" then ParametersNode.new(tree_ptr, node_ptr, source)
        when "PM_PARENTHESES_NODE" then ParenthesesNode.new(tree_ptr, node_ptr, source)
        when "PM_PINNED_EXPRESSION_NODE" then PinnedExpressionNode.new(tree_ptr, node_ptr, source)
        when "PM_PINNED_VARIABLE_NODE" then PinnedVariableNode.new(tree_ptr, node_ptr, source)
        when "PM_POST_EXECUTION_NODE" then PostExecutionNode.new(tree_ptr, node_ptr, source)
        when "PM_PRE_EXECUTION_NODE" then PreExecutionNode.new(tree_ptr, node_ptr, source)
        when "PM_PROGRAM_NODE" then ProgramNode.new(tree_ptr, node_ptr, source)
        when "PM_RANGE_NODE" then RangeNode.new(tree_ptr, node_ptr, source)
        when "PM_RATIONAL_NODE" then RationalNode.new(tree_ptr, node_ptr, source)
        when "PM_REDO_NODE" then RedoNode.new(tree_ptr, node_ptr, source)
        when "PM_REGULAR_EXPRESSION_NODE" then RegularExpressionNode.new(tree_ptr, node_ptr, source)
        when "PM_REQUIRED_KEYWORD_PARAMETER_NODE" then RequiredKeywordParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_REQUIRED_PARAMETER_NODE" then RequiredParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_RESCUE_MODIFIER_NODE" then RescueModifierNode.new(tree_ptr, node_ptr, source)
        when "PM_RESCUE_NODE" then RescueNode.new(tree_ptr, node_ptr, source)
        when "PM_REST_PARAMETER_NODE" then RestParameterNode.new(tree_ptr, node_ptr, source)
        when "PM_RETRY_NODE" then RetryNode.new(tree_ptr, node_ptr, source)
        when "PM_RETURN_NODE" then ReturnNode.new(tree_ptr, node_ptr, source)
        when "PM_SELF_NODE" then SelfNode.new(tree_ptr, node_ptr, source)
        when "PM_SHAREABLE_CONSTANT_NODE" then ShareableConstantNode.new(tree_ptr, node_ptr, source)
        when "PM_SINGLETON_CLASS_NODE" then SingletonClassNode.new(tree_ptr, node_ptr, source)
        when "PM_SOURCE_ENCODING_NODE" then SourceEncodingNode.new(tree_ptr, node_ptr, source)
        when "PM_SOURCE_FILE_NODE" then SourceFileNode.new(tree_ptr, node_ptr, source)
        when "PM_SOURCE_LINE_NODE" then SourceLineNode.new(tree_ptr, node_ptr, source)
        when "PM_SPLAT_NODE" then SplatNode.new(tree_ptr, node_ptr, source)
        when "PM_STATEMENTS_NODE" then StatementsNode.new(tree_ptr, node_ptr, source)
        when "PM_STRING_NODE" then StringNode.new(tree_ptr, node_ptr, source)
        when "PM_SUPER_NODE" then SuperNode.new(tree_ptr, node_ptr, source)
        when "PM_SYMBOL_NODE" then SymbolNode.new(tree_ptr, node_ptr, source)
        when "PM_TRUE_NODE" then TrueNode.new(tree_ptr, node_ptr, source)
        when "PM_UNDEF_NODE" then UndefNode.new(tree_ptr, node_ptr, source)
        when "PM_UNLESS_NODE" then UnlessNode.new(tree_ptr, node_ptr, source)
        when "PM_UNTIL_NODE" then UntilNode.new(tree_ptr, node_ptr, source)
        when "PM_WHEN_NODE" then WhenNode.new(tree_ptr, node_ptr, source)
        when "PM_WHILE_NODE" then WhileNode.new(tree_ptr, node_ptr, source)
        when "PM_X_STRING_NODE" then XStringNode.new(tree_ptr, node_ptr, source)
        when "PM_YIELD_NODE" then YieldNode.new(tree_ptr, node_ptr, source)
        else Node.new(tree_ptr, node_ptr, source)
        end
      end
    end

    class Location
      attr_reader :start_offset, :end_offset

      def initialize(source, start_offset, end_offset)
        @source = source
        @start_offset = start_offset
        @end_offset = end_offset
      end

      def length
        @end_offset - @start_offset
      end

      def slice
        @source.byteslice(@start_offset, length) || ""
      end
    end

    class Comment
      attr_reader :location

      def initialize(location)
        @location = location
      end
    end

    class ParseError
      attr_reader :location, :message

      def initialize(location, message)
        @location = location
        @message = message
      end
    end

    class ParseResult
      attr_reader :value, :errors, :comments

      def initialize(tree_ptr, source)
        @tree_ptr = tree_ptr
        @source = source
        @closed = false

        root_ptr = Bridge.mochi_prism_root(tree_ptr)
        @value = if root_ptr
                   Bridge.wrap_node(tree_ptr, root_ptr, source)
                 else
                   Node.new(tree_ptr, nil, source)
                 end

        @errors = []
        err_count = Bridge.mochi_prism_error_count(tree_ptr)
        i = 0
        while i < err_count
          es = Bridge.mochi_prism_error_start_offset(tree_ptr, i)
          ee = Bridge.mochi_prism_error_end_offset(tree_ptr, i)
          msg = Bridge.mochi_prism_error_message(tree_ptr, i)
          @errors << ParseError.new(Location.new(source, es < 0 ? 0 : es, ee < es ? (es < 0 ? 0 : es) : ee), msg)
          i += 1
        end

        @comments = []
        cmt_count = Bridge.mochi_prism_comment_count(tree_ptr)
        j = 0
        while j < cmt_count
          cs = Bridge.mochi_prism_comment_start_offset(tree_ptr, j)
          ce = Bridge.mochi_prism_comment_end_offset(tree_ptr, j)
          @comments << Comment.new(Location.new(source, cs < 0 ? 0 : cs, ce < cs ? (cs < 0 ? 0 : cs) : ce))
          j += 1
        end
      end

      def close
        return if @closed

        @closed = true
        tptr = @tree_ptr
        Bridge.mochi_prism_tree_free(tptr) if tptr
      end
    end

    class Node
      def initialize(tree_ptr, node_ptr, source)
        @tree_ptr = tree_ptr
        @node_ptr = node_ptr
        @source = source
      end

      def location
        nptr = @node_ptr
        return Location.new(@source, 0, 0) unless nptr

        s = Bridge.mochi_prism_node_start_offset(@tree_ptr, nptr)
        e = Bridge.mochi_prism_node_end_offset(@tree_ptr, nptr)
        Location.new(@source, s < 0 ? 0 : s, e < s ? (s < 0 ? 0 : s) : e)
      end

      def compact_child_nodes
        out = []
        nptr = @node_ptr
        return out unless nptr

        count = Bridge.mochi_prism_node_child_count(nptr)
        i = 0
        while i < count
          child_ptr = Bridge.mochi_prism_node_child_at(nptr, i)
          out << Bridge.wrap_node(@tree_ptr, child_ptr, @source) if child_ptr
          i += 1
        end
        out
      end

      def name
        nptr = @node_ptr
        return :"" unless nptr

        Bridge.mochi_prism_node_name(@tree_ptr, nptr).to_sym
      end

      def attribute_write?
        nptr = @node_ptr
        return false unless nptr

        Bridge.mochi_prism_call_is_attribute_write(nptr) != 0
      end

      def variable_call?
        nptr = @node_ptr
        return false unless nptr

        Bridge.mochi_prism_call_is_variable_call(nptr) != 0
      end

      def safe_navigation?
        nptr = @node_ptr
        return false unless nptr

        Bridge.mochi_prism_call_is_safe_navigation(nptr) != 0
      end

      def opening_loc = loc_field(Bridge::LOC_OPENING)
      def closing_loc = loc_field(Bridge::LOC_CLOSING)
      def operator_loc = loc_field(Bridge::LOC_OPERATOR)
      def message_loc = loc_field(Bridge::LOC_MESSAGE)
      def name_loc = loc_field(Bridge::LOC_NAME)
      def content_loc = loc_field(Bridge::LOC_CONTENT)
      def value_loc = loc_field(Bridge::LOC_VALUE)
      def equal_loc = loc_field(Bridge::LOC_EQUAL)
      def call_operator_loc = loc_field(Bridge::LOC_CALL_OPERATOR)
      def inheritance_operator_loc = loc_field(Bridge::LOC_INHERITANCE_OPERATOR)
      def if_keyword_loc = loc_field(Bridge::LOC_IF_KEYWORD)
      def end_keyword_loc = loc_field(Bridge::LOC_END_KEYWORD)
      def keyword_loc = loc_field(Bridge::LOC_KEYWORD)
      def lparen_loc = loc_field(Bridge::LOC_LPAREN)
      def rparen_loc = loc_field(Bridge::LOC_RPAREN)

      def statements
        nptr = @node_ptr
        return nil unless nptr

        ptr = Bridge.mochi_prism_node_field(nptr, Bridge::FIELD_STATEMENTS)
        return nil unless ptr

        StatementsNode.new(@tree_ptr, ptr, @source)
      end

      def arguments
        nptr = @node_ptr
        return nil unless nptr

        ptr = Bridge.mochi_prism_node_field(nptr, Bridge::FIELD_ARGUMENTS)
        return nil unless ptr

        ArgumentsNode.new(@tree_ptr, ptr, @source)
      end

      def body = node_field(Bridge::FIELD_BODY)
      def receiver = node_field(Bridge::FIELD_RECEIVER)
      def superclass = node_field(Bridge::FIELD_SUPERCLASS)
      def constant_path = node_field(Bridge::FIELD_CONSTANT_PATH)
      def expression = node_field(Bridge::FIELD_EXPRESSION)
      def parameters = node_field(Bridge::FIELD_PARAMETERS)
      def block = node_field(Bridge::FIELD_BLOCK)
      def value = node_field(Bridge::FIELD_VALUE)
      def key = node_field(Bridge::FIELD_KEY)
      def parent = node_field(Bridge::FIELD_PARENT)
      def target = node_field(Bridge::FIELD_TARGET)
      def write = node_field(Bridge::FIELD_WRITE)
      def left = node_field(Bridge::FIELD_LEFT)
      def right = node_field(Bridge::FIELD_RIGHT)
      def predicate = node_field(Bridge::FIELD_PREDICATE)
      def subsequent = node_field(Bridge::FIELD_SUBSEQUENT)
      def else_clause = node_field(Bridge::FIELD_ELSE_CLAUSE)
      def rescue_clause = node_field(Bridge::FIELD_RESCUE_CLAUSE)
      def ensure_clause = node_field(Bridge::FIELD_ENSURE_CLAUSE)
      def reference = node_field(Bridge::FIELD_REFERENCE)
      def index = node_field(Bridge::FIELD_INDEX)
      def collection = node_field(Bridge::FIELD_COLLECTION)
      def pattern = node_field(Bridge::FIELD_PATTERN)
      def rescue_expression = node_field(Bridge::FIELD_RESCUE_EXPRESSION)
      def new_name = node_field(Bridge::FIELD_NEW_NAME)
      def old_name = node_field(Bridge::FIELD_OLD_NAME)
      def call = node_field(Bridge::FIELD_CALL)
      def rest = node_field(Bridge::FIELD_REST)
      def keyword_rest = node_field(Bridge::FIELD_KEYWORD_REST)
      def variable = node_field(Bridge::FIELD_VARIABLE)

      def parts = node_list(Bridge::LIST_PARTS)
      def elements = node_list(Bridge::LIST_ELEMENTS)
      def lefts = node_list(Bridge::LIST_LEFTS)
      def rights = node_list(Bridge::LIST_RIGHTS)
      def requireds = node_list(Bridge::LIST_REQUIREDS)
      def optionals = node_list(Bridge::LIST_OPTIONALS)
      def posts = node_list(Bridge::LIST_POSTS)
      def keywords = node_list(Bridge::LIST_KEYWORDS)
      def locals = node_list(Bridge::LIST_LOCALS)
      def conditions = node_list(Bridge::LIST_CONDITIONS)
      def exceptions = node_list(Bridge::LIST_EXCEPTIONS)
      def names = node_list(Bridge::LIST_NAMES)

      private

      def loc_field(kind)
        nptr = @node_ptr
        return nil unless nptr
        return nil if Bridge.mochi_prism_loc_present(nptr, kind) == 0

        s = Bridge.mochi_prism_loc_start(@tree_ptr, nptr, kind)
        e = Bridge.mochi_prism_loc_end(@tree_ptr, nptr, kind)
        return nil if s < 0 || e < s

        Location.new(@source, s, e)
      end

      def node_field(kind)
        nptr = @node_ptr
        return nil unless nptr

        ptr = Bridge.mochi_prism_node_field(nptr, kind)
        return nil unless ptr

        Bridge.wrap_node(@tree_ptr, ptr, @source)
      end

      def node_list(kind)
        out = []
        nptr = @node_ptr
        return out unless nptr

        len = Bridge.mochi_prism_node_list_len(nptr, kind)
        i = 0
        while i < len
          ptr = Bridge.mochi_prism_node_list_at(nptr, kind, i)
          out << Bridge.wrap_node(@tree_ptr, ptr, @source) if ptr
          i += 1
        end
        out
      end
    end

    class AliasGlobalVariableNode < Node; end
    class AliasMethodNode < Node; end
    class AlternationPatternNode < Node; end
    class AndNode < Node; end

    class ArgumentsNode < Node
      def arguments
        node_list(Bridge::LIST_ARGUMENTS)
      end
    end

    class ArrayNode < Node; end
    class ArrayPatternNode < Node; end
    class AssocNode < Node; end
    class AssocSplatNode < Node; end
    class BackReferenceReadNode < Node; end
    class BeginNode < Node; end
    class BlockArgumentNode < Node; end
    class BlockLocalVariableNode < Node; end
    class BlockNode < Node; end
    class BlockParametersNode < Node; end
    class BlockParameterNode < Node; end
    class BreakNode < Node; end
    class CallAndWriteNode < Node; end
    class CallNode < Node; end
    class CallOperatorWriteNode < Node; end
    class CallOrWriteNode < Node; end
    class CallTargetNode < Node; end
    class CapturePatternNode < Node; end
    class CaseMatchNode < Node; end
    class CaseNode < Node; end
    class ClassNode < Node; end
    class ClassVariableAndWriteNode < Node; end
    class ClassVariableOperatorWriteNode < Node; end
    class ClassVariableOrWriteNode < Node; end
    class ClassVariableReadNode < Node; end
    class ClassVariableTargetNode < Node; end
    class ClassVariableWriteNode < Node; end
    class ConstantAndWriteNode < Node; end
    class ConstantOperatorWriteNode < Node; end
    class ConstantOrWriteNode < Node; end
    class ConstantPathAndWriteNode < Node; end
    class ConstantPathNode < Node; end
    class ConstantPathOperatorWriteNode < Node; end
    class ConstantPathOrWriteNode < Node; end
    class ConstantPathTargetNode < Node; end
    class ConstantPathWriteNode < Node; end
    class ConstantReadNode < Node; end
    class ConstantTargetNode < Node; end
    class ConstantWriteNode < Node; end
    class DefinedNode < Node; end
    class DefNode < Node; end
    class ElseNode < Node; end
    class EmbeddedStatementsNode < Node; end
    class EmbeddedVariableNode < Node; end
    class EnsureNode < Node; end
    class FalseNode < Node; end
    class FindPatternNode < Node; end
    class FlipFlopNode < Node; end
    class FloatNode < Node; end
    class ForwardingArgumentsNode < Node; end
    class ForwardingParameterNode < Node; end
    class ForwardingSuperNode < Node; end
    class ForNode < Node; end
    class GlobalVariableAndWriteNode < Node; end
    class GlobalVariableOperatorWriteNode < Node; end
    class GlobalVariableOrWriteNode < Node; end
    class GlobalVariableReadNode < Node; end
    class GlobalVariableTargetNode < Node; end
    class GlobalVariableWriteNode < Node; end
    class HashNode < Node; end
    class HashPatternNode < Node; end
    class IfNode < Node; end
    class ImaginaryNode < Node; end
    class ImplicitNode < Node; end
    class ImplicitRestNode < Node; end
    class IndexAndWriteNode < Node; end
    class IndexOperatorWriteNode < Node; end
    class IndexOrWriteNode < Node; end
    class IndexTargetNode < Node; end
    class InstanceVariableAndWriteNode < Node; end
    class InstanceVariableOperatorWriteNode < Node; end
    class InstanceVariableOrWriteNode < Node; end
    class InstanceVariableReadNode < Node; end
    class InstanceVariableTargetNode < Node; end
    class InstanceVariableWriteNode < Node; end
    class IntegerNode < Node; end
    class InterpolatedMatchLastLineNode < Node; end
    class InterpolatedRegularExpressionNode < Node; end
    class InterpolatedStringNode < Node; end
    class InterpolatedSymbolNode < Node; end
    class InterpolatedXStringNode < Node; end
    class InNode < Node; end
    class ItLocalVariableReadNode < Node; end
    class ItParametersNode < Node; end
    class KeywordHashNode < Node; end
    class KeywordRestParameterNode < Node; end
    class LambdaNode < Node; end
    class LocalVariableAndWriteNode < Node; end
    class LocalVariableOperatorWriteNode < Node; end
    class LocalVariableOrWriteNode < Node; end
    class LocalVariableReadNode < Node; end
    class LocalVariableTargetNode < Node; end
    class LocalVariableWriteNode < Node; end
    class MatchLastLineNode < Node; end
    class MatchPredicateNode < Node; end
    class MatchRequiredNode < Node; end
    class MatchWriteNode < Node; end
    class MissingNode < Node; end
    class ModuleNode < Node; end
    class MultiTargetNode < Node; end
    class MultiWriteNode < Node; end
    class NextNode < Node; end
    class NilNode < Node; end
    class NoKeywordsParameterNode < Node; end
    class NumberedParametersNode < Node; end
    class NumberedReferenceReadNode < Node; end
    class OptionalKeywordParameterNode < Node; end
    class OptionalParameterNode < Node; end
    class OrNode < Node; end
    class ParametersNode < Node; end
    class ParenthesesNode < Node; end
    class PinnedExpressionNode < Node; end
    class PinnedVariableNode < Node; end
    class PostExecutionNode < Node; end
    class PreExecutionNode < Node; end
    class ProgramNode < Node; end
    class RangeNode < Node; end
    class RationalNode < Node; end
    class RedoNode < Node; end
    class RegularExpressionNode < Node; end
    class RequiredKeywordParameterNode < Node; end
    class RequiredParameterNode < Node; end
    class RescueModifierNode < Node; end
    class RescueNode < Node; end
    class RestParameterNode < Node; end
    class RetryNode < Node; end
    class ReturnNode < Node; end
    class SelfNode < Node; end
    class ShareableConstantNode < Node; end
    class SingletonClassNode < Node; end
    class SourceEncodingNode < Node; end
    class SourceFileNode < Node; end
    class SourceLineNode < Node; end
    class SplatNode < Node; end

    class StatementsNode < Node
      def body
        node_list(Bridge::LIST_BODY)
      end
    end

    class StringNode < Node; end
    class SuperNode < Node; end
    class SymbolNode < Node; end
    class TrueNode < Node; end
    class UndefNode < Node; end
    class UnlessNode < Node; end
    class UntilNode < Node; end
    class WhenNode < Node; end
    class WhileNode < Node; end
    class XStringNode < Node; end
    class YieldNode < Node; end

    def self.parse(source)
      src = source.to_s
      tree_ptr = Bridge.mochi_prism_parse(src, src.bytesize)
      raise RuntimeError, "Prism failed to parse source" unless tree_ptr

      ParseResult.new(tree_ptr, src)
    end
  end
end
