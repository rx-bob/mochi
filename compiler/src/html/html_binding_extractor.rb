# typed: strict

require "sorbet-runtime"
require_relative "html_dom"
require_relative "each_row_template"
require_relative "dom_attributes"

module Mochi
  module TreeSitter
    class PathBinding
      extend T::Sig
      sig { returns(T::Array[Integer]) }
      attr_reader :path
      sig { returns(String) }
      attr_reader :type, :expression
      sig { returns(T.nilable(String)) }
      attr_reader :attr_name

      sig { params(path: T::Array[Integer], type: String, expression: String, attr_name: T.nilable(String)).void }
      def initialize(path, type, expression, attr_name = nil)
        @path = T.let(path, T::Array[Integer])
        @type = T.let(type, String)
        @expression = T.let(expression, String)
        @attr_name = T.let(attr_name, T.nilable(String))
      end
    end

    class HTMLBindingExtractor
      extend T::Sig

      class Result
        extend T::Sig
        sig { returns(String) }
        attr_reader :html
        sig { returns(T::Array[PathBinding]) }
        attr_reader :bindings
        sig { params(html: String, bindings: T::Array[PathBinding]).void }
        def initialize(html, bindings)
          @html = T.let(html, String)
          @bindings = T.let(bindings, T::Array[PathBinding])
        end
      end

      sig { params(html: String, context: Mochi::EachRowDomContext).returns(Result) }
      def self.extract(html, context = Mochi::EachRowDomContext.new)
        body = Mochi::EachRowCompiler.fragment_root(html, context)
        return Result.new(html, []) unless body
        bindings = T.let([], T::Array[PathBinding])
        body.children.each_with_index do |child, index|
          walk(child, [index], bindings)
        end
        final_html = body.inner_html
        Result.new(final_html, bindings)
      end

      sig { params(node: Mochi::HtmlDom::Node, current_path: T::Array[Integer], bindings: T::Array[PathBinding]).void }
      def self.walk(node, current_path, bindings)
        if node.text?
          text = node.text
          if text.include?("{") && text.include?("}")
            node.content = " "
            bindings << PathBinding.new(current_path, "text", text)
          end
        else
          remove_attributes = T.let([], T::Array[String])
          DomAttributes.read(node).each do |key, value|
            if value.include?("{") && value.include?("}")
              bindings << PathBinding.new(current_path, "attribute", value, key)
              remove_attributes << key
            end
          end
          remove_attributes.each { |key| node.remove_attribute(key) }
        end

        node.children.each_with_index do |child, index|
          walk(child, current_path + [index], bindings)
        end
      end
      private_class_method :walk
    end
  end
end
