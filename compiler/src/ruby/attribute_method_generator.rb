# typed: true

require "sorbet-runtime"
require "cgi"
require_relative "../html/conditional_processor"
require_relative "../html/template_expression"
require_relative "../html/each_row_template"
require_relative "inject_utils"

module Mochi
  class AttributeMethodGenerator
    extend T::Sig
    sig { params(ruby_code: String, class_name: String, conditionals: T::Array[T.untyped]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, conditionals)
      return ruby_code if conditionals.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      return ruby_code unless insertion
      InjectUtils.insert_code(ruby_code, insertion, conditionals.map { |conditional| generate_method(conditional) }.join("\n"))
    end

    sig { params(conditional: T.untyped, method_name: String, scope: T::Array[EachRowScope]).returns(String) }
    def self.generate_method(conditional, method_name = "__mochi_attr_cond_#{conditional.id}", scope = [])
      source = conditional.original_string
      blocks = ConditionalProcessor.extract_conditionals(source).sort_by(&:start_pos)
      body = +"    _parts = []\n"
      last_pos = T.let(0, Integer)
      blocks.each do |block|
        if block.start_pos > last_pos
          body << "    _parts << \"#{escape_and_interpolate(source[last_pos...block.start_pos].to_s)}\"\n"
        end
        block.branches.each_with_index do |branch, index|
          body << (index.zero? ? "    if #{branch.condition}\n" : branch.condition ? "    elsif #{branch.condition}\n" : "    else\n")
          body << "      _parts << \"#{escape_and_interpolate(branch.content)}\"\n"
        end
        body << "    end\n"
        last_pos = block.end_pos
      end
      body << "    _parts << \"#{escape_and_interpolate(source[last_pos..].to_s)}\"\n" if last_pos < source.length
      body << "    _parts.join\n"
      params, assignments = scope_parameters(scope)
      "\n  # auto-generated attribute conditional method\n  def #{method_name}(#{params.join(", ")})\n#{assignments.join("\n")}\n#{body}  end\n"
    end

    sig { params(scope: T::Array[EachRowScope]).returns([T::Array[String], T::Array[String]]) }
    def self.scope_parameters(scope)
      params = []
      assignments = []
      scope.each_with_index do |entry, depth|
        item_param = "__mochi_scope_#{depth}_item"
        index_param = "__mochi_scope_#{depth}_index"
        params.concat([item_param, index_param])
        assignments << "    #{entry.item_name} = #{item_param}"
        assignments << "    #{entry.index_name} = #{index_param}" unless entry.index_name == entry.item_name
        assignments << "    index = #{index_param}" unless entry.index_name == "index" || entry.item_name == "index"
      end
      [params, assignments]
    end
    sig { params(text: String).returns(String) }
    def self.escape_and_interpolate(text)
      escaped = TemplateExpressionParser.escape_literal_braces(text)
      output = +""
      cursor = T.let(0, Integer)
      TemplateExpressionParser.new.scan(escaped, "attribute").each do |expression|
        output << literal_part(escaped.byteslice(cursor, [expression.template_start - cursor, 0].max).to_s)
        output << "\#{#{expression.source}}"
        cursor = expression.template_end
      end
      output << literal_part(escaped.byteslice(cursor, [escaped.bytesize - cursor, 0].max).to_s)
      output
    end

    sig { params(text: String).returns(String) }
    def self.literal_part(text)
      CGI.unescapeHTML(text.gsub("\uE000", "{").gsub("\uE001", "}")).dump[1...-1].to_s
    end
    private_class_method :literal_part
  end
end
