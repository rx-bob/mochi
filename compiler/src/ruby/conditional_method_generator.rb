# typed: strict

require "sorbet-runtime"
require_relative "../tree-sitter/class_extractor"
require_relative "inject_utils"
require_relative "../webcomponents/binding_manifest"

module Mochi
  class ConditionalMethodGenerator
    extend T::Sig
    METHOD_PREFIX = "__mochi_cond_"

    sig { params(ruby_code: String, class_name: String, bindings: T::Array[BindingDescriptor]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, bindings)
      conditionals = bindings.select { |binding| binding.kind == "cond" }
      return ruby_code if conditionals.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      return ruby_code unless insertion
      generated = conditionals.map { |binding| generate_method(binding) }.join("\n")
      InjectUtils.insert_code(ruby_code, insertion, generated)
    end

    sig { params(binding: BindingDescriptor).returns(String) }
    def self.generate_method(binding)
      expression = binding.getter_expr || "#{METHOD_PREFIX}#{binding.id}"
      method_name = expression.match?(/\A[a-zA-Z_][a-zA-Z0-9_]*[!?]?\z/) ? expression : "#{METHOD_PREFIX}#{binding.id}"
      branches = binding.branches
      body = +""
      branches.each_with_index do |branch, index|
        condition = branch.condition
        if index.zero?
          body << "    if #{condition}\n"
        elsif condition
          body << "    elsif #{condition}\n"
        else
          body << "    else\n"
        end
        body << "      #{index}\n"
      end
      unless branches.any? { |branch| branch.condition.nil? }
        body << "    else\n      -1\n"
      end
      body << "    end\n"
      "\n  # auto-generated conditional method\n  def #{method_name}\n#{body}  end\n"
    end
  end
end
