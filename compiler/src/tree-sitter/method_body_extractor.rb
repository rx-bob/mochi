# typed: strict

require "sorbet-runtime"
require "set"
require_relative "ruby_parser"
require_relative "string_extractor"
require_relative "source_slicer"
require_relative "../ruby/ruby_def"

module Mochi
  module TreeSitter
    class MethodBodyExtractor
      extend T::Sig

      sig { params(source_or_root: T.any(String, Node), class_name: String, source: T.nilable(String)).returns(T::Hash[String, RubyDef]) }
      def self.extract_method_bodies(source_or_root, class_name, source = nil)
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| extract_method_bodies_from_node(root, class_name, source_or_root) }
        else
          raise ArgumentError, "source is required with a parsed syntax node" unless source
          extract_method_bodies_from_node(source_or_root, class_name, source)
        end
      end

      sig { params(root: Node, class_name: String, source: String).returns(T::Hash[String, RubyDef]) }
      def self.extract_method_bodies_from_node(root, class_name, source)
        class_node = find_class_by_name(root, class_name)
        class_node ? extract_method_bodies_from_class(class_node, class_name, source) : {}
      end

      sig { params(class_node: Node, class_name: String, source: String, details_for: T.nilable(T::Array[String])).returns(T::Hash[String, RubyDef]) }
      def self.extract_method_bodies_from_class(class_node, class_name, source, details_for = nil)
        methods = T.let({}, T::Hash[String, RubyDef])
        body = class_node.child_by_field_name("body")
        return methods unless body
        source_lines = T.let(nil, T.nilable(T::Array[String]))
        body.each_named_child do |child|
          next unless child.type == "method"
          name_node = child.child_by_field_name("name")
          next unless name_node
          mname = name_node.text
          if details_for && !details_for.include?(mname)
            methods[mname] = RubyDef.new(mname, "/todo", class_name, [], [], nil, nil, nil, child.start_point.row + 1)
          else
            raw_string = StringExtractor.extract_string_from_method_node(child)
            raw_range = StringExtractor.string_source_range(child)
            if raw_string.nil?
              source_lines ||= source.lines
              mbody = extract_body_as_lines(child, source_lines)
            else
              mbody = []
            end
            methods[mname] = RubyDef.new(mname, "/todo", class_name, mbody, details_for ? [] : extract_parameters(child),
              raw_string, raw_range && raw_range[0], raw_range && raw_range[1], child.start_point.row + 1)
          end
        end
        methods
      end

      sig { params(source_or_root: T.any(String, Node), class_name: String).returns(T::Set[String]) }
      def self.extract_attribute_readers(source_or_root, class_name)
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| extract_attribute_readers_from_node(root, class_name) }
        else
          extract_attribute_readers_from_node(source_or_root, class_name)
        end
      end

      sig { params(root: Node, class_name: String).returns(T::Set[String]) }
      def self.extract_attribute_readers_from_node(root, class_name)
        class_node = find_class_by_name(root, class_name)
        class_node ? extract_attribute_readers_from_class(class_node) : Set.new
      end

      sig { params(class_node: Node).returns(T::Set[String]) }
      def self.extract_attribute_readers_from_class(class_node)
        readers = T.let(Set.new, T::Set[String])
        body = class_node.child_by_field_name("body")
        return readers unless body
        body.each_named_child do |child|
          next unless %w[call command].include?(child.type)
          field = child.type == "call" ? "method" : "name"
          method = child.child_by_field_name(field)
          next unless method && %w[attr_reader attr_accessor].include?(method.text)
          args = child.child_by_field_name("arguments")
          next unless args
          args.each_named_child do |argument|
            readers.add(argument.text.delete_prefix(":")) if argument.type == "simple_symbol"
          end
        end
        readers
      end

      sig { params(source_or_root: T.any(String, Node), class_name: String, method_names: T::Array[String], source: T.nilable(String)).returns(String) }
      def self.remove_methods(source_or_root, class_name, method_names, source = nil)
        if method_names.empty?
          return source_or_root if source_or_root.is_a?(String)
          return T.must(source)
        end
        if source_or_root.is_a?(String)
          with_tree(source_or_root) { |root| remove_methods_from_node(root, source_or_root, class_name, method_names) }
        else
          raise ArgumentError, "source is required with a parsed syntax node" unless source
          remove_methods_from_node(source_or_root, source, class_name, method_names)
        end
      end

      sig { params(root: Node, source: String, class_name: String, method_names: T::Array[String]).returns(String) }
      def self.remove_methods_from_node(root, source, class_name, method_names)
        return source if method_names.empty?
        class_node = find_class_by_name(root, class_name)
        return source unless class_node
        SourceSlicer.remove_ranges(source, method_ranges_from_class(class_node, method_names))
      end

      sig { params(class_node: Node, method_names: T::Array[String]).returns(T::Array[T::Array[Integer]]) }
      def self.method_ranges_from_class(class_node, method_names)
        ranges = T.let([], T::Array[T::Array[Integer]])
        body = class_node.child_by_field_name("body")
        return ranges unless body
        body.each_named_child do |child|
          next unless child.type == "method"
          name = child.child_by_field_name("name")
          ranges << [child.start_byte, child.end_byte] if name && method_names.include?(name.text)
        end
        ranges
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

      sig { params(node: Node, class_name: String).returns(T.nilable(Node)) }
      def self.find_class_by_name(node, class_name)
        if node.type == "class" && extract_class_name(node.child_by_field_name("name")) == class_name
          return node
        end
        node.each_named_child do |child|
          result = find_class_by_name(child, class_name)
          return result if result
        end
        nil
      end
      private_class_method :find_class_by_name

      sig { params(name_node: T.nilable(Node)).returns(String) }
      def self.extract_class_name(name_node)
        return "" unless name_node
        case name_node.type
        when "constant" then name_node.text
        when "scope_resolution" then extract_scope_resolution(name_node)
        else ""
        end
      end
      private_class_method :extract_class_name

      sig { params(node: Node).returns(String) }
      def self.extract_scope_resolution(node)
        parts = T.let([], T::Array[String])
        scope = node.child_by_field_name("scope")
        parts << (scope.type == "constant" ? scope.text : extract_scope_resolution(scope)) if scope
        name = node.child_by_field_name("name")
        parts << name.text if name
        parts.join("::")
      end
      private_class_method :extract_scope_resolution

      sig { params(method_node: Node, class_name: String, source: String, source_lines: T::Array[String]).returns(T.nilable(RubyDef)) }
      def self.extract_method_def(method_node, class_name, source, source_lines)
        name = method_node.child_by_field_name("name")
        return nil unless name
        parameters = extract_parameters(method_node)
        body = extract_body_as_lines(method_node, source_lines)
        raw_string = StringExtractor.extract_string_from_method_node(method_node)
        raw_range = StringExtractor.string_source_range(method_node)
        RubyDef.new(name.text, "/todo", class_name, body, parameters, raw_string,
          raw_range && raw_range[0], raw_range && raw_range[1], method_node.start_point.row + 1)
      end
      private_class_method :extract_method_def

      sig { params(method_node: Node).returns(T::Array[String]) }
      def self.extract_parameters(method_node)
        parameters = method_node.child_by_field_name("parameters")
        return [] unless parameters
        result = T.let([], T::Array[String])
        parameters.each_named_child { |parameter| result << parameter.text }
        result
      end
      private_class_method :extract_parameters

      sig { params(method_node: Node, source_lines: T::Array[String]).returns(T::Array[String]) }
      def self.extract_body_as_lines(method_node, source_lines)
        start_row = method_node.start_point.row
        end_row = method_node.end_point.row
        return [] if start_row >= source_lines.length
        source_lines[start_row..[end_row, source_lines.length - 1].min].to_a.map(&:chomp)
      end
      private_class_method :extract_body_as_lines
    end
  end
end
