# typed: strict

require "sorbet-runtime"
require "set"
require_relative "ruby_parser"
require_relative "class_decl"
require_relative "property_extractor"

module Mochi
  module TreeSitter
    class ClassExtractor
      extend T::Sig

      sig { params(source_or_root: T.any(String, Node)).returns(T::Array[String]) }
      def self.extract_class_names(source_or_root)
        extract_class_decls(source_or_root).select(&:class?).map(&:name)
      end

      sig { params(source_or_root: T.any(String, Node)).returns(String) }
      def self.class_name(source_or_root)
        extract_class_names(source_or_root).first || ""
      end

      sig { params(source_or_root: T.any(String, Node)).returns(T::Array[ClassDecl]) }
      def self.extract_class_decls(source_or_root)
        if source_or_root.is_a?(String)
          parser = RubyParser.new
          tree = parser.parse(source_or_root)
          declarations = extract_declarations_from_node(tree.root_node)
          parser.close
          declarations
        else
          extract_declarations_from_node(source_or_root)
        end
      end

      sig { params(node: Node).returns(T.nilable(String)) }
      def self.declaration_name(node)
        name_node = node.child_by_field_name("name")
        return nil unless name_node

        case name_node.type
        when "constant"
          name_node.text
        when "scope_resolution"
          extract_scope_resolution(name_node)
        else
          nil
        end
      end

      sig { params(source: String).returns(T.nilable(String)) }
      def self.extract_superclass(source)
        parser = RubyParser.new
        tree = parser.parse(source)
        class_node = find_first_class(tree.root_node)
        superclass = class_node&.child_by_field_name("superclass")
        result = superclass && constant_name(superclass)
        tree.close
        parser.close
        result
      end

      sig { params(node: Node).returns(T.nilable(String)) }
      def self.constant_name(node)
        case node.type
        when "constant", "scope_resolution"
          node.text.delete_prefix("::")
        when "superclass"
          node.each_named_child do |child|
            name = constant_name(child)
            return name if name
          end
          nil
        else
          nil
        end
      end

      sig { params(root: Node).returns(T::Array[ClassDecl]) }
      def self.extract_declarations_from_node(root)
        declarations = T.let([], T::Array[ClassDecl])
        visit_declarations(root, [], declarations)
        declarations
      end
      private_class_method :extract_declarations_from_node

      sig { params(node: Node, enclosing: T::Array[Node], results: T::Array[ClassDecl]).void }
      def self.visit_declarations(node, enclosing, results)
        return if %w[method singleton_method call command assignment hash array string interpolated_string block do_block].include?(node.type)
        if %w[class module].include?(node.type)
          name = declaration_name(node)
          if name
            body = node.child_by_field_name("body")
            method_names, readers = collect_body_metadata(body)
            tag_name = PropertyExtractor.extract_property_from_body(body, "@tag_name") if body
            wrapper = enclosing.first
            point = node.start_point
            results << ClassDecl.new(
              node: node,
              name: name,
              kind: node.type,
              start_byte: node.start_byte,
              end_byte: node.end_byte,
              line: point.row + 1,
              enclosing: enclosing.filter_map { |parent| declaration_name(parent) },
              wrapper_start_byte: wrapper ? wrapper.start_byte : node.start_byte,
              wrapper_end_byte: wrapper ? wrapper.end_byte : node.end_byte,
              tag_name: tag_name,
              method_names: method_names,
              attribute_readers: readers
            )
          end
        end

        enclosing << node if %w[class module].include?(node.type)
        node.each_named_child { |child| visit_declarations(child, enclosing, results) }
        enclosing.pop if %w[class module].include?(node.type)
      end
      private_class_method :visit_declarations

      sig { params(body: T.nilable(Node)).returns([T::Array[String], T::Set[String]]) }
      def self.collect_body_metadata(body)
        method_names = T.let([], T::Array[String])
        readers = T.let(Set.new, T::Set[String])
        return [method_names, readers] unless body

        body.each_named_child do |child|
          if child.type == "method"
            method_name = child.child_by_field_name("name")
            method_names << method_name.text if method_name
            next
          end
          next unless %w[call command].include?(child.type)

          field = child.type == "call" ? "method" : "name"
          method_name = child.child_by_field_name(field)
          next unless method_name && %w[attr_reader attr_accessor].include?(method_name.text)

          arguments = child.child_by_field_name("arguments")
          next unless arguments

          arguments.each_named_child do |argument|
            readers.add(argument.text.delete_prefix(":")) if argument.type == "simple_symbol"
          end
        end
        [method_names, readers]
      end
      private_class_method :collect_body_metadata

      sig { params(node: Node).returns(String) }
      def self.extract_scope_resolution(node)
        parts = T.let([], T::Array[String])
        scope = node.child_by_field_name("scope")
        if scope
          if scope.type == "constant"
            parts << scope.text
          elsif scope.type == "scope_resolution"
            parts << extract_scope_resolution(scope)
          end
        end
        name = node.child_by_field_name("name")
        parts << name.text if name
        parts.join("::")
      end
      private_class_method :extract_scope_resolution

      sig { params(node: Node).returns(T.nilable(Node)) }
      def self.find_first_class(node)
        return node if node.type == "class"

        node.each_named_child do |child|
          found = find_first_class(child)
          return found if found
        end
        nil
      end
      private_class_method :find_first_class
    end
  end
end
