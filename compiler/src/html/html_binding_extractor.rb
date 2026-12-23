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
        if RUBY_ENGINE == "spinel"
          return extract_goose(html, context)
        end
        body = Mochi::EachRowCompiler.fragment_root(html, context)
        return Result.new(html, []) unless body
        bindings = T.let([], T::Array[PathBinding])
        body.children.each_with_index do |child, index|
          walk(child, [index], bindings)
        end
        final_html = body.inner_html
        Result.new(final_html, bindings)
      end

      sig { params(html: String, context: Mochi::EachRowDomContext).returns(Result) }
      def self.extract_goose(html, context)
        ctx_tag = context.tag
        ctx_ns = context.namespace
        raw = Mochi::GooseHtmlBridge.mochi_goose_html_extract_bindings(html, html.bytesize, ctx_tag, ctx_tag.bytesize, ctx_ns, ctx_ns.bytesize)
        raw_b = raw.b
        nl1 = raw_b.index("\n")
        return Result.new(html, []) unless nl1
        html_len = raw.byteslice(0, nl1).to_i
        cursor = nl1 + 1
        final_html = raw.byteslice(cursor, html_len).to_s
        cursor += html_len + 1
        nl2 = raw_b.index("\n", cursor)
        return Result.new(final_html, []) unless nl2
        count = raw.byteslice(cursor, nl2 - cursor).to_i
        cursor = nl2 + 1
        bindings = T.let([], T::Array[PathBinding])
        i = 0
        while i < count
          nl = raw_b.index("\n", cursor)
          break unless nl
          header = raw.byteslice(cursor, nl - cursor).to_s
          parts = header.split("\t", 4)
          cursor = nl + 1
          if parts.length == 4
            kind = parts[0].to_s
            path_csv = parts[1].to_s
            attr_len = parts[2].to_i
            expr_len = parts[3].to_i
            attr_name = attr_len > 0 ? raw.byteslice(cursor, attr_len).to_s : nil
            expr = raw.byteslice(cursor + attr_len, expr_len).to_s
            cursor += attr_len + expr_len + 1
            path_arr = T.let([], T::Array[Integer])
            path_csv.split(",").each { |seg| path_arr << seg.to_i unless seg.empty? }
            type = kind == "T" ? "text" : "attribute"
            bindings << PathBinding.new(path_arr, type, expr, attr_name)
          end
          i += 1
        end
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
