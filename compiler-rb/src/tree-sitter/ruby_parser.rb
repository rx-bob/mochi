# typed: strict

require "sorbet-runtime"
require_relative "bindings"

module Mochi
  module TreeSitter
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

    class Node
      extend T::Sig

      sig { returns(T.untyped) }
      attr_reader :raw

      sig { returns(String) }
      attr_reader :source

      sig { params(raw: T.untyped, source: String, owner: T.untyped).void }
      def initialize(raw, source, owner = nil)
        @raw = T.let(raw, T.untyped)
        @source = T.let(source, String)
        @owner = T.let(owner, T.untyped)
      end

      sig { returns(String) }
      def type
        Native.ts_node_type(@raw)
      end

      sig { returns(T::Boolean) }
      def null?
        Native.ts_node_is_null(@raw)
      end

      sig { returns(Integer) }
      def child_count
        Native.ts_node_child_count(@raw)
      end

      sig { returns(Integer) }
      def named_child_count
        Native.ts_node_named_child_count(@raw)
      end

      sig { params(index: Integer).returns(Node) }
      def child(index)
        Node.new(Native.ts_node_child(@raw, index), @source, @owner)
      end

      sig { params(index: Integer).returns(Node) }
      def named_child(index)
        Node.new(Native.ts_node_named_child(@raw, index), @source, @owner)
      end

      sig { params(field_name: String).returns(T.nilable(Node)) }
      def child_by_field_name(field_name)
        node = Native.ts_node_child_by_field_name(@raw, field_name, field_name.bytesize)
        candidate = Node.new(node, @source, @owner)
        candidate.null? ? nil : candidate
      end

      sig { returns(String) }
      def text
        @source.byteslice(start_byte, end_byte - start_byte) || ""
      end

      sig { returns(Integer) }
      def start_byte
        Native.ts_node_start_byte(@raw)
      end

      sig { returns(Integer) }
      def end_byte
        Native.ts_node_end_byte(@raw)
      end

      sig { returns(T::Boolean) }
      def has_error?
        Native.ts_node_has_error(@raw)
      end

      sig { returns(T::Boolean) }
      def missing?
        Native.ts_node_is_missing(@raw)
      end

      sig { returns(Point) }
      def start_point
        point = Native.ts_node_start_point(@raw)
        Point.new(point[:row], point[:column])
      end

      sig { returns(Point) }
      def end_point
        point = Native.ts_node_end_point(@raw)
        Point.new(point[:row], point[:column])
      end

      sig { returns(String) }
      def to_s
        pointer = Native.ts_node_string(@raw)
        result = pointer.read_string
        Native.free(pointer)
        result
      end

      sig { params(block: T.proc.params(node: Node).void).void }
      def each_child(&block)
        child_count.times { |index| block.call(child(index)) }
      end

      sig { params(block: T.proc.params(node: Node).void).void }
      def each_named_child(&block)
        named_child_count.times { |index| block.call(named_child(index)) }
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
        @parser = T.let(Native.ts_parser_new, T.untyped)
        @closed = T.let(false, T::Boolean)
        raise "Failed to set Ruby language" unless Native.ts_parser_set_language(@parser, Native.tree_sitter_ruby)
      end

      sig { params(source: String).returns(Tree) }
      def parse(source)
        @on_parse&.call(source)
        self.class.on_parse&.call(source)
        pointer = Native.pointer_for(source)
        tree = Native.ts_parser_parse_string(@parser, Native.null_pointer, pointer, source.bytesize)
        Tree.new(tree, source)
      end

      sig { void }
      def close
        return if @closed

        @closed = true
        Native.ts_parser_delete(@parser)
      end

      sig { void }
      def finalize
        close
      end
    end

    class Tree
      extend T::Sig

      sig { params(tree: T.untyped, source: String).void }
      def initialize(tree, source)
        @tree = T.let(tree, T.untyped)
        @source = T.let(source, String)
        @closed = T.let(false, T::Boolean)
      end

      sig { returns(Node) }
      def root_node
        Node.new(Native.ts_tree_root_node(@tree), @source, self)
      end

      sig { void }
      def close
        return if @closed

        @closed = true
        Native.ts_tree_delete(@tree)
      end

      sig { void }
      def finalize
        close
      end
    end
  end
end
