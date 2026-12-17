# typed: strict

require "sorbet-runtime"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    class InstanceVarAnalyzer
      module Category
        State = :state
        Constant = :constant
        Derived = :derived
      end

      class VariableInfo
      extend T::Sig

      sig { returns(String) }
      attr_reader :name
      sig { returns(Integer) }
      attr_accessor :writes, :reads
      sig { returns(T::Boolean) }
      attr_accessor :is_bound, :attr_mutated, :initialized_in_constructor, :written_outside_constructor

      sig { params(name: String).void }
      def initialize(name)
        @name = T.let(name, String)
        @writes = T.let(0, Integer)
        @reads = T.let(0, Integer)
        @is_bound = T.let(false, T::Boolean)
        @attr_mutated = T.let(false, T::Boolean)
        @initialized_in_constructor = T.let(false, T::Boolean)
        @written_outside_constructor = T.let(false, T::Boolean)
      end

      sig { returns(Symbol) }
      def category
        return Category::State if @attr_mutated || @written_outside_constructor
        return Category::Constant if @initialized_in_constructor && !@written_outside_constructor

        Category::Derived
      end
      end
    end

    class InstanceVarAnalyzer
      extend T::Sig

      sig { params(source_or_root: T.any(String, Node)).returns(T::Array[VariableInfo]) }
      def self.analyze(source_or_root)
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| analyze_node(root, false) }
        else
          analyze_node(source_or_root, false)
        end
      end

      sig { params(root: Node, skip_nested: T::Boolean, current_method: T.nilable(String)).returns(T::Array[VariableInfo]) }
      def self.analyze_node(root, skip_nested, current_method = nil)
        variables = T.let({}, T::Hash[String, VariableInfo])
        visit_node(root, variables, current_method, false, skip_nested)
        variables.values
      end

      sig { params(class_node: Node).returns(T::Array[VariableInfo]) }
      def self.analyze_class(class_node)
        body = class_node.child_by_field_name("body")
        body ? analyze_node(body, true) : []
      end

      sig { params(source: String, block: T.proc.params(root: Node).returns(T.untyped)).returns(T.untyped) }
      def self.with_tree(source, &block)
        parser = RubyParser.new
        tree = parser.parse(source)
        block.call(tree.root_node)
      ensure
        tree&.close
        parser&.close
      end
      private_class_method :with_tree

      sig { params(variables: T::Hash[String, VariableInfo], name: String).returns(VariableInfo) }
      def self.get_var(variables, name)
        variables[name] ||= VariableInfo.new(name)
      end
      private_class_method :get_var

      sig do
        params(
          node: Node,
          variables: T::Hash[String, VariableInfo],
          current_method: T.nilable(String),
          is_write: T::Boolean,
          skip_nested: T::Boolean
        ).void
      end
      def self.visit_node(node, variables, current_method, is_write, skip_nested)
        return if skip_nested && %w[class module].include?(node.type)

        if node.type == "method"
          method_name = node.child_by_field_name("name")
          current_method = method_name.text if method_name
        end

        method_name = nil
        arguments = nil
        if %w[call command].include?(node.type)
          field = node.type == "call" ? "method" : "name"
          method = node.child_by_field_name(field)
          method_name = method.text if method
          arguments = node.child_by_field_name("arguments")
        end

        if method_name && %w[attr_accessor attr_writer attr_reader].include?(method_name) && arguments
          arguments.each_named_child do |argument|
            next unless argument.type == "simple_symbol"
            info = get_var(variables, "@#{argument.text.delete_prefix(":")}")
            info.attr_mutated = true if %w[attr_accessor attr_writer].include?(method_name)
            info.reads += 1 if %w[attr_accessor attr_reader].include?(method_name)
          end
        end

        if %w[assignment operator_assignment].include?(node.type)
          left = node.child_by_field_name("left")
          right = node.child_by_field_name("right")
          visit_node(left, variables, current_method, true, skip_nested) if left
          visit_node(right, variables, current_method, false, skip_nested) if right
          return
        end

        if node.type == "instance_variable"
          info = get_var(variables, node.text)
          info.is_bound = true if current_method == "html"
          if is_write
            info.writes += 1
            if current_method == "initialize"
              info.initialized_in_constructor = true
            else
              info.written_outside_constructor = true
            end
          else
            info.reads += 1
          end
        end

        if current_method == "html" && node.type == "string_content"
          node.text.scan(/\{([^}]+)\}/) do |captures|
            inner = (captures.is_a?(Array) ? captures.first.to_s : captures.to_s).strip
            next if ["else", "end"].include?(inner) || %w[if each elsif unless].any? { |keyword| inner.start_with?("#{keyword} ") }
            next unless inner.match?(/\A@[a-zA-Z0-9_]+\z/)

            info = get_var(variables, inner)
            info.is_bound = true
            info.reads += 1
          end
        end

        node.each_named_child do |child|
          visit_node(child, variables, current_method, false, skip_nested)
        end
      end
      private_class_method :visit_node
    end
  end
end
