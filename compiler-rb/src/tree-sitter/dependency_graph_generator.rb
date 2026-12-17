# typed: strict

require "sorbet-runtime"
require_relative "ruby_parser"
require_relative "instance_var_analyzer"
require_relative "../html/html_binding_extractor"

module Mochi
  module TreeSitter
    class DomOperation
      extend T::Sig
      sig { returns(T::Array[Integer]) }
      attr_reader :path
      sig { returns(String) }
      attr_reader :type
      sig { returns(T.nilable(String)) }
      attr_reader :attr_name
      sig { params(path: T::Array[Integer], type: String, attr_name: T.nilable(String)).void }
      def initialize(path, type, attr_name = nil)
        @path = T.let(path, T::Array[Integer])
        @type = T.let(type, String)
        @attr_name = T.let(attr_name, T.nilable(String))
      end
    end

    class DependencyGraphGenerator
      extend T::Sig

      class Result
        extend T::Sig
        sig { returns(T::Hash[String, T::Array[DomOperation]]) }
        attr_reader :dependencies
        sig { params(dependencies: T::Hash[String, T::Array[DomOperation]]).void }
        def initialize(dependencies)
          @dependencies = T.let(dependencies, T::Hash[String, T::Array[DomOperation]])
        end
      end

      KEYWORDS = T.let(%w[if else elsif end unless while until case when then do begin rescue true false nil self super].freeze, T::Array[String])

      sig { params(source: String).returns(Result) }
      def self.generate(source)
        bound_vars = InstanceVarAnalyzer.analyze(source).select(&:is_bound)
        parser = RubyParser.new
        tree = parser.parse(source)
        html_string = extract_html_method_string(tree.root_node)
        dependencies = T.let(Hash.new { |hash, name| hash[name] = [] }, T::Hash[String, T::Array[DomOperation]])

        if html_string
          html_result = HTMLBindingExtractor.extract(html_string)
          html_result.bindings.each do |binding|
            binding.expression.scan(/\{@([a-zA-Z0-9_]+)\}/).flatten.each do |name|
              var_name = "@#{name}"
              if bound_vars.any? { |variable| variable.name == var_name }
                T.must(dependencies[var_name]) << DomOperation.new(binding.path, binding.type, binding.attr_name)
              end
            end
            binding.expression.scan(/\{([a-zA-Z0-9_]+)\}/).flatten.each do |name|
              next if KEYWORDS.include?(name)
              var_name = "@#{name}"
              if bound_vars.any? { |variable| variable.name == var_name }
                T.must(dependencies[var_name]) << DomOperation.new(binding.path, binding.type, binding.attr_name)
              end
            end
          end
        end
        Result.new(dependencies)
      ensure
        tree&.close
        parser&.close
      end

      sig { params(node: Node).returns(T.nilable(String)) }
      def self.extract_html_method_string(node)
        if node.type == "method" && node.child_by_field_name("name")&.text == "html"
          return find_string_content(node)
        end
        node.each_named_child do |child|
          result = extract_html_method_string(child)
          return result if result
        end
        nil
      end
      private_class_method :extract_html_method_string

      sig { params(node: Node).returns(T.nilable(String)) }
      def self.find_string_content(node)
        if node.type == "string"
          content = +""
          node.each_child do |child|
            case child.type
            when "string_content", "escape_sequence"
              content << child.text
            when "interpolation"
              inner = child.text[2...-1] || ""
              content << "\#{#{inner}}"
            end
          end
          return content unless content.empty?
          text = node.text
          return text[1...-1] || "" if text.start_with?("\"") || text.start_with?("'")
          return text
        end

        node.each_named_child do |child|
          result = find_string_content(child)
          return result if result
        end
        nil
      end
      private_class_method :find_string_content
    end
  end
end
