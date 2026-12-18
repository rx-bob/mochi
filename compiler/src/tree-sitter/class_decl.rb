# typed: strict

require "sorbet-runtime"
require "set"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    # Metadata scoped to one declaration, including reopened Ruby classes.
    class ClassDecl
      extend T::Sig

      sig { returns(Node) }
      attr_reader :node
      sig { returns(String) }
      attr_reader :name, :simple_name, :qualified_name, :kind
      sig { returns(Integer) }
      attr_reader :start_byte, :end_byte, :line, :wrapper_start_byte, :wrapper_end_byte
      sig { returns(T::Array[String]) }
      attr_reader :enclosing, :method_names
      sig { returns(T.nilable(String)) }
      attr_reader :tag_name
      sig { returns(T::Set[String]) }
      attr_reader :attribute_readers

      sig do
        params(
          node: Node,
          name: String,
          kind: String,
          start_byte: Integer,
          end_byte: Integer,
          line: Integer,
          enclosing: T::Array[String],
          wrapper_start_byte: Integer,
          wrapper_end_byte: Integer,
          tag_name: T.nilable(String),
          method_names: T::Array[String],
          attribute_readers: T::Set[String]
        ).void
      end
      def initialize(node:, name:, kind:, start_byte:, end_byte:, line:, enclosing:, wrapper_start_byte:, wrapper_end_byte:, tag_name:, method_names:, attribute_readers:)
        @node = T.let(node, Node)
        @name = T.let(name, String)
        @kind = T.let(kind, String)
        @start_byte = T.let(start_byte, Integer)
        @end_byte = T.let(end_byte, Integer)
        @line = T.let(line, Integer)
        @enclosing = T.let(enclosing, T::Array[String])
        @wrapper_start_byte = T.let(wrapper_start_byte, Integer)
        @wrapper_end_byte = T.let(wrapper_end_byte, Integer)
        @tag_name = T.let(tag_name, T.nilable(String))
        @method_names = T.let(method_names, T::Array[String])
        @attribute_readers = T.let(attribute_readers, T::Set[String])
        @simple_name = T.let(name.split("::").last || "", String)
        @qualified_name = T.let((enclosing + [name]).reject(&:empty?).join("::"), String)
      end

      sig { returns(T::Boolean) }
      def class?
        @kind == "class"
      end

      sig { returns(T::Boolean) }
      def component?
        !@tag_name.nil?
      end

      sig { returns(T::Array[Integer]) }
      def range
        [@start_byte, @end_byte]
      end

      sig { params(file: String).returns(String) }
      def location(file)
        "#{file}:#{@line}"
      end

      sig { returns(T::Boolean) }
      def has_html
        @method_names.include?("html")
      end

      sig { returns(T::Boolean) }
      def has_css
        @method_names.include?("css")
      end
    end
  end
end
