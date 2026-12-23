# typed: strict

require "sorbet-runtime"
require "set"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    class SourceSymbols
      extend T::Sig

      sig { returns(T::Array[String]) }
      attr_reader :exports, :references, :method_calls

      sig do
        params(
          exports: T::Array[String],
          references: T::Array[String],
          method_calls: T::Array[String]
        ).void
      end
      def initialize(exports:, references:, method_calls:)
        @exports = T.let(exports, T::Array[String])
        @references = T.let(references, T::Array[String])
        @method_calls = T.let(method_calls, T::Array[String])
      end
    end

    # Constants and optional aggregation calls owned by one Ruby source unit.
    class SourceSymbolExtractor
      extend T::Sig

      sig { params(source: String).returns(SourceSymbols) }
      def self.extract(source)
        exports = Set.new
        references = Set.new
        method_calls = Set.new
        if RUBY_ENGINE == "spinel"
          raw = Prism::Bridge.mochi_prism_extract_symbols(source, source.bytesize)
          lines = raw.split("\n")
          i = 0
          while i < lines.length
            line = lines[i]
            i += 1
            next if line.nil? || line.bytesize < 3
            kind = line.getbyte(0)
            name = line.byteslice(2, line.bytesize - 2)
            next if name.nil? || name.empty?
            if kind == 69 # 'E'
              exports.add(name)
            elsif kind == 82 # 'R'
              references.add(name)
            elsif kind == 77 # 'M'
              method_calls.add(name)
            end
          end
          return SourceSymbols.new(
            exports: exports.to_a.sort,
            references: references.to_a.sort,
            method_calls: method_calls.to_a.sort
          )
        end
        parser = RubyParser.new
        tree = parser.parse(source)
        root = tree.root_node

        collect_exports(root, exports, "")
        collect(root, exports, references, method_calls, "")
        tree.close
        parser.close

        SourceSymbols.new(
          exports: exports.to_a.sort,
          references: references.to_a.sort,
          method_calls: method_calls.to_a.sort
        )
      end

      sig { params(scope: String, name: String).returns(String) }
      def self.qualify(scope, name)
        return name.delete_prefix("::") if name.start_with?("::")

        scope.empty? ? name : "#{scope}::#{name}"
      end
      private_class_method :qualify

      sig { params(set: T::Set[String], name: T.nilable(String)).void }
      def self.add_constant(set, name)
        return unless name

        normalized = name.strip
        set.add(normalized) unless normalized.empty?
      end
      private_class_method :add_constant

      sig { params(node: Node, exports: T::Set[String], scope: String).void }
      def self.collect_exports(node, exports, scope)
        if %w[class module].include?(node.type)
          name = node.child_by_field_name("name")
          scope = qualify(scope, name.text) if name
          add_constant(exports, scope) if name
        elsif node.type == "assignment"
          left = node.child_by_field_name("left")
          if left && %w[constant scope_resolution].include?(left.type)
            add_constant(exports, qualify(scope, left.text))
          end
        end
        node.each_named_child { |child| collect_exports(child, exports, scope) }
      end
      private_class_method :collect_exports

      sig do
        params(
          node: Node,
          exports: T::Set[String],
          references: T::Set[String],
          method_calls: T::Set[String],
          scope: String
        ).void
      end
      def self.collect(node, exports, references, method_calls, scope)
        case node.type
        when "class", "module"
          name = node.child_by_field_name("name")
          scope = qualify(scope, name.text) if name
        when "constant"
          local = qualify(scope, node.text)
          add_constant(references, exports.include?(local) ? local : node.text)
        when "scope_resolution"
          text = node.text
          add_constant(references, text)
          add_constant(references, text.split("::").first)
          return
        when "call"
          if node.child_by_field_name("receiver")
            method = node.child_by_field_name("method")
            method_calls.add(method.text) if method && %w[sum min max].include?(method.text)
          end
        end

        node.each_named_child do |child|
          collect(child, exports, references, method_calls, scope)
        end
      end
      private_class_method :collect
    end
  end
end
