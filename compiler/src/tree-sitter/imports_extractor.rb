# typed: strict

require "sorbet-runtime"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    class ImportCall
      extend T::Sig

      sig { returns(String) }
      attr_reader :method, :path

      sig { returns(Integer) }
      attr_reader :line, :column

      sig { params(method: String, path: String, line: Integer, column: Integer).void }
      def initialize(method, path, line, column)
        @method = T.let(method, String)
        @path = T.let(path, String)
        @line = T.let(line, Integer)
        @column = T.let(column, Integer)
      end
    end

    class ImportError < StandardError; end

    class ImportsExtractor
      extend T::Sig

      SUPPORTED_METHODS = T.let(%w[require require_relative].freeze, T::Array[String])
      UNSUPPORTED_LOADING_METHODS = T.let(%w[load autoload require_tree require_dependency].freeze, T::Array[String])

      sig { params(source_or_root: T.any(String, Node)).returns(T::Array[String]) }
      def self.extract_imports(source_or_root)
        extract_import_calls(source_or_root).map(&:path)
      end

      sig { params(source_or_root: T.any(String, Node), source_path: String).returns(T::Array[ImportCall]) }
      def self.extract_import_calls(source_or_root, source_path = "")
        return extract_import_calls_from_node(source_or_root, source_path) if source_or_root.is_a?(Node)

        parser = RubyParser.new
        tree = parser.parse(source_or_root)
        calls = extract_import_calls_from_node(tree.root_node, source_path)
        tree.close
        parser.close
        calls
      rescue StandardError
        tree&.close
        parser&.close
        raise
      end

      sig { params(root: Node, source_path: String).returns(T::Array[ImportCall]) }
      def self.extract_import_calls_from_node(root, source_path = "")
        results = T.let([], T::Array[ImportCall])
        visit_node(root, results, source_path)
        results
      end

      sig { params(node: Node, results: T::Array[ImportCall], source_path: String).void }
      def self.visit_node(node, results, source_path)
        if %w[call command].include?(node.type)
          import = extract_import_from_call(node, source_path)
          results << import if import
        end
        node.each_named_child { |child| visit_node(child, results, source_path) }
      end
      private_class_method :visit_node

      sig { params(call_node: Node, source_path: String).returns(T.nilable(ImportCall)) }
      def self.extract_import_from_call(call_node, source_path)
        field = call_node.type == "call" ? "method" : "name"
        method_node = call_node.child_by_field_name(field)
        return nil unless method_node

        method_name = method_node.text
        if UNSUPPORTED_LOADING_METHODS.include?(method_name)
          raise ImportError,
            "unsupported Ruby loading expression '#{method_name}' at #{location(call_node, source_path)}; " \
            "Mochi supports static require and require_relative boundaries"
        end
        return nil unless SUPPORTED_METHODS.include?(method_name)

        arguments_node = call_node.child_by_field_name("arguments")
        unless arguments_node
          raise ImportError,
            "unsupported dynamic Ruby #{method_name} at #{location(call_node, source_path)}; " \
            "use one literal string path"
        end

        arguments = T.let([], T::Array[Node])
        arguments_node.each_named_child { |argument| arguments << argument }
        unless arguments.size == 1 && T.must(arguments.first).type == "string"
          raise ImportError,
            "unsupported dynamic Ruby #{method_name} at #{location(call_node, source_path)}; " \
            "use one literal string path"
        end

        string_node = T.must(arguments.first)
        string_node.each_named_child do |child|
          if child.type == "interpolation"
            raise ImportError,
              "unsupported dynamic Ruby #{method_name} at #{location(call_node, source_path)}; " \
              "interpolated paths cannot be resolved at build time"
          end
        end

        path = extract_string_content(string_node)
        if path.empty?
          raise ImportError,
            "unsupported empty Ruby #{method_name} at #{location(call_node, source_path)}; " \
            "use one literal string path"
        end

        point = call_node.start_point
        ImportCall.new(method_name, path, point.row + 1, point.column + 1)
      end
      private_class_method :extract_import_from_call

      sig { params(node: Node, source_path: String).returns(String) }
      def self.location(node, source_path)
        path = source_path.empty? ? "Ruby source" : source_path
        point = node.start_point
        "#{path}:#{point.row + 1}:#{point.column + 1}"
      end
      private_class_method :location

      sig { params(string_node: Node).returns(String) }
      def self.extract_string_content(string_node)
        found = T.let(nil, T.nilable(String))
        string_node.each_named_child do |child|
          found = child.text if child.type == "string_content"
        end
        return found if found

        text = string_node.text
        return text[1...-1] || "" if (text.start_with?("\"") && text.end_with?("\"")) || (text.start_with?("'") && text.end_with?("'"))

        text
      end
      private_class_method :extract_string_content
    end
  end
end
