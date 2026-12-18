# typed: true

module Prism
  def self.parse(source, **options); end

  class Location
    def start_offset; end
    def end_offset; end
    def start_line; end
    def end_line; end
    def start_column; end
    def end_column; end
    def length; end
    def slice; end
  end

  class Comment
    def location; end
    def slice; end
  end

  class ParseError
    def type; end
    def message; end
    def location; end
  end

  class ParseResult
    def value; end
    def comments; end
    def errors; end
    def warnings; end
    def source; end
  end

  class Node
    def location; end
    def slice; end
    def compact_child_nodes; end
    def child_nodes; end
  end

  class ProgramNode < Node
    def statements; end
  end

  class StatementsNode < Node
    def body; end
  end

  class ClassNode < Node
    def constant_path; end
    def inheritance_operator_loc; end
    def superclass; end
    def body; end
  end

  class ModuleNode < Node
    def constant_path; end
    def body; end
  end

  class SingletonClassNode < Node
    def expression; end
    def body; end
  end

  class DefNode < Node
    def name; end
    def name_loc; end
    def receiver; end
    def parameters; end
    def lparen_loc; end
    def rparen_loc; end
    def body; end
    def end_keyword_loc; end
  end

  class ParametersNode < Node
    def requireds; end
    def optionals; end
    def rest; end
    def posts; end
    def keywords; end
    def keyword_rest; end
    def block; end
  end

  class BlockParametersNode < Node
    def parameters; end
    def locals; end
  end

  class RequiredParameterNode < Node
    def name; end
  end

  class OptionalParameterNode < Node
    def name; end
    def name_loc; end
    def value; end
  end

  class RestParameterNode < Node
    def name; end
    def name_loc; end
  end

  class RequiredKeywordParameterNode < Node
    def name; end
    def name_loc; end
  end

  class OptionalKeywordParameterNode < Node
    def name; end
    def name_loc; end
    def value; end
  end

  class KeywordRestParameterNode < Node
    def name; end
    def name_loc; end
  end

  class BlockParameterNode < Node
    def name; end
    def name_loc; end
  end

  class ForwardingParameterNode < Node; end
  class NoKeywordsParameterNode < Node; end
  class ItParametersNode < Node; end
  class NumberedParametersNode < Node; end

  class CallNode < Node
    def receiver; end
    def call_operator_loc; end
    def name; end
    def message_loc; end
    def opening_loc; end
    def arguments; end
    def closing_loc; end
    def equal_loc; end
    def block; end
    def variable_call?; end
    def attribute_write?; end
  end

  class ArgumentsNode < Node
    def arguments; end
  end

  class BlockNode < Node
    def opening_loc; end
    def parameters; end
    def body; end
    def closing_loc; end
  end

  class BlockArgumentNode < Node
    def expression; end
  end

  class LambdaNode < Node
    def parameters; end
    def body; end
    def opening_loc; end
    def closing_loc; end
  end

  class SuperNode < Node
    def keyword_loc; end
    def lparen_loc; end
    def arguments; end
    def rparen_loc; end
    def block; end
  end

  class ForwardingSuperNode < Node
    def block; end
  end

  class YieldNode < Node
    def arguments; end
  end

  class ReturnNode < Node
    def arguments; end
  end

  class BreakNode < Node
    def arguments; end
  end

  class NextNode < Node
    def arguments; end
  end

  class RedoNode < Node; end
  class RetryNode < Node; end
  class ForwardingArgumentsNode < Node; end

  class StringNode < Node
    def opening_loc; end
    def content_loc; end
    def closing_loc; end
  end

  class InterpolatedStringNode < Node
    def opening_loc; end
    def parts; end
    def closing_loc; end
  end

  class SymbolNode < Node
    def opening_loc; end
    def value_loc; end
    def closing_loc; end
  end

  class InterpolatedSymbolNode < Node
    def opening_loc; end
    def parts; end
    def closing_loc; end
  end

  class RegularExpressionNode < Node
    def opening_loc; end
    def content_loc; end
    def closing_loc; end
  end

  class InterpolatedRegularExpressionNode < Node
    def opening_loc; end
    def parts; end
    def closing_loc; end
  end

  class XStringNode < Node
    def opening_loc; end
    def content_loc; end
    def closing_loc; end
  end

  class InterpolatedXStringNode < Node
    def opening_loc; end
    def parts; end
    def closing_loc; end
  end

  class EmbeddedStatementsNode < Node
    def statements; end
  end

  class EmbeddedVariableNode < Node
    def variable; end
  end

  class ArrayNode < Node
    def opening_loc; end
    def elements; end
    def closing_loc; end
  end

  class HashNode < Node
    def elements; end
  end

  class KeywordHashNode < Node
    def elements; end
  end

  class AssocNode < Node
    def key; end
    def value; end
    def operator_loc; end
  end

  class AssocSplatNode < Node
    def value; end
  end

  class SplatNode < Node
    def expression; end
  end

  class ParenthesesNode < Node
    def body; end
  end

  class ConstantReadNode < Node
    def name; end
  end

  class ConstantTargetNode < Node
    def name; end
  end

  class ConstantPathNode < Node
    def parent; end
    def name; end
    def name_loc; end
  end

  class ConstantPathTargetNode < Node
    def parent; end
    def name; end
    def name_loc; end
  end

  class ConstantWriteNode < Node
    def name_loc; end
    def value; end
  end

  class ConstantPathWriteNode < Node
    def target; end
    def value; end
  end

  class LocalVariableReadNode < Node; end
  class LocalVariableTargetNode < Node; end
  class BlockLocalVariableNode < Node; end
  class ItLocalVariableReadNode < Node; end

  class LocalVariableWriteNode < Node
    def name_loc; end
    def value; end
  end

  class InstanceVariableReadNode < Node; end
  class InstanceVariableTargetNode < Node; end

  class InstanceVariableWriteNode < Node
    def name_loc; end
    def value; end
  end

  class ClassVariableReadNode < Node; end
  class ClassVariableTargetNode < Node; end

  class ClassVariableWriteNode < Node
    def name_loc; end
    def value; end
  end

  class GlobalVariableReadNode < Node; end
  class GlobalVariableTargetNode < Node; end

  class GlobalVariableWriteNode < Node
    def name_loc; end
    def value; end
  end

  class NumberedReferenceReadNode < Node; end
  class BackReferenceReadNode < Node; end
  class SourceFileNode < Node; end
  class SourceLineNode < Node; end
  class SourceEncodingNode < Node; end

  class LocalVariableOperatorWriteNode < Node
    def name_loc; end
    def value; end
  end
  class LocalVariableAndWriteNode < Node
    def name_loc; end
    def value; end
  end
  class LocalVariableOrWriteNode < Node
    def name_loc; end
    def value; end
  end

  class InstanceVariableOperatorWriteNode < Node
    def name_loc; end
    def value; end
  end
  class InstanceVariableAndWriteNode < Node
    def name_loc; end
    def value; end
  end
  class InstanceVariableOrWriteNode < Node
    def name_loc; end
    def value; end
  end

  class ClassVariableOperatorWriteNode < Node
    def name_loc; end
    def value; end
  end
  class ClassVariableAndWriteNode < Node
    def name_loc; end
    def value; end
  end
  class ClassVariableOrWriteNode < Node
    def name_loc; end
    def value; end
  end

  class GlobalVariableOperatorWriteNode < Node
    def name_loc; end
    def value; end
  end
  class GlobalVariableAndWriteNode < Node
    def name_loc; end
    def value; end
  end
  class GlobalVariableOrWriteNode < Node
    def name_loc; end
    def value; end
  end

  class ConstantOperatorWriteNode < Node
    def name_loc; end
    def value; end
  end
  class ConstantAndWriteNode < Node
    def name_loc; end
    def value; end
  end
  class ConstantOrWriteNode < Node
    def name_loc; end
    def value; end
  end

  class ConstantPathOperatorWriteNode < Node
    def target; end
    def value; end
  end
  class ConstantPathAndWriteNode < Node
    def target; end
    def value; end
  end
  class ConstantPathOrWriteNode < Node
    def target; end
    def value; end
  end

  class CallOperatorWriteNode < Node
    def receiver; end
    def message_loc; end
    def value; end
  end
  class CallAndWriteNode < Node
    def receiver; end
    def message_loc; end
    def value; end
  end
  class CallOrWriteNode < Node
    def receiver; end
    def message_loc; end
    def value; end
  end

  class IndexOperatorWriteNode < Node
    def receiver; end
    def opening_loc; end
    def arguments; end
    def closing_loc; end
    def value; end
  end
  class IndexAndWriteNode < Node
    def receiver; end
    def opening_loc; end
    def arguments; end
    def closing_loc; end
    def value; end
  end
  class IndexOrWriteNode < Node
    def receiver; end
    def opening_loc; end
    def arguments; end
    def closing_loc; end
    def value; end
  end

  class MultiWriteNode < Node
    def lefts; end
    def rest; end
    def rights; end
    def lparen_loc; end
    def rparen_loc; end
    def value; end
  end

  class MultiTargetNode < Node
    def lefts; end
    def rest; end
    def rights; end
  end

  class CallTargetNode < Node
    def receiver; end
    def message_loc; end
  end

  class IndexTargetNode < Node
    def receiver; end
    def opening_loc; end
    def arguments; end
    def closing_loc; end
  end

  class AndNode < Node
    def left; end
    def operator_loc; end
    def right; end
  end

  class OrNode < Node
    def left; end
    def operator_loc; end
    def right; end
  end

  class IfNode < Node
    def if_keyword_loc; end
    def predicate; end
    def statements; end
    def subsequent; end
    def end_keyword_loc; end
  end

  class ElseNode < Node
    def statements; end
  end

  class UnlessNode < Node
    def predicate; end
    def statements; end
    def else_clause; end
    def end_keyword_loc; end
  end

  class WhileNode < Node
    def predicate; end
    def statements; end
    def closing_loc; end
  end

  class UntilNode < Node
    def predicate; end
    def statements; end
    def closing_loc; end
  end

  class CaseNode < Node
    def predicate; end
    def conditions; end
    def else_clause; end
  end

  class CaseMatchNode < Node
    def predicate; end
    def conditions; end
    def else_clause; end
  end

  class WhenNode < Node
    def conditions; end
    def statements; end
  end

  class InNode < Node
    def pattern; end
    def statements; end
  end

  class ForNode < Node
    def index; end
    def collection; end
    def statements; end
  end

  class BeginNode < Node
    def statements; end
    def rescue_clause; end
    def else_clause; end
    def ensure_clause; end
  end

  class RescueNode < Node
    def exceptions; end
    def operator_loc; end
    def reference; end
    def statements; end
    def subsequent; end
  end

  class RescueModifierNode < Node
    def expression; end
    def rescue_expression; end
  end

  class EnsureNode < Node
    def statements; end
  end

  class DefinedNode < Node
    def value; end
  end

  class RangeNode < Node
    def left; end
    def right; end
  end

  class AliasMethodNode < Node
    def new_name; end
    def old_name; end
  end

  class AliasGlobalVariableNode < Node
    def new_name; end
    def old_name; end
  end

  class UndefNode < Node
    def names; end
  end

  class IntegerNode < Node; end
  class FloatNode < Node; end
  class RationalNode < Node; end
  class ImaginaryNode < Node; end
  class TrueNode < Node; end
  class FalseNode < Node; end
  class NilNode < Node; end
  class SelfNode < Node; end
  class MissingNode < Node; end
  class ImplicitNode < Node; end
  class ImplicitRestNode < Node; end
  class ShareableConstantNode < Node
    def write; end
  end
  class FlipFlopNode < Node
    def left; end
    def right; end
  end
  class MatchPredicateNode < Node
    def value; end
    def pattern; end
  end
  class MatchRequiredNode < Node
    def value; end
    def pattern; end
  end
  class MatchWriteNode < Node
    def call; end
  end
  class MatchLastLineNode < Node; end
  class InterpolatedMatchLastLineNode < Node
    def parts; end
  end
  class PreExecutionNode < Node
    def statements; end
  end
  class PostExecutionNode < Node
    def statements; end
  end
  class ArrayPatternNode < Node; end
  class HashPatternNode < Node; end
  class FindPatternNode < Node; end
  class AlternationPatternNode < Node; end
  class CapturePatternNode < Node; end
  class PinnedExpressionNode < Node; end
  class PinnedVariableNode < Node; end
end
