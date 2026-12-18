# typed: true

require "sorbet-runtime"
require_relative "../html/each_row_template"
require_relative "attribute_method_generator"
require_relative "inject_utils"

module Mochi
  class AttributeHashGenerator
    extend T::Sig
    sig { params(ruby_code: String, class_name: String, hashes: T::Array[T.untyped]).returns(String) }
    def self.inject_methods_into_class(ruby_code, class_name, hashes)
      return ruby_code if hashes.empty?
      insertion = InjectUtils.find_class_end_line_start(ruby_code, class_name)
      return ruby_code unless insertion
      InjectUtils.insert_code(ruby_code, insertion, hashes.map { |hash| generate_method(hash) }.join("\n"))
    end

    sig { params(hash: T.untyped, method_name: String, scope: T::Array[EachRowScope]).returns(String) }
    def self.generate_method(hash, method_name = "__mochi_attr_hash_#{hash.id}", scope = [])
      inner = hash.original_string.delete_prefix("{{").delete_suffix("}}").strip
      params, assignments = AttributeMethodGenerator.scope_parameters(scope)
      prelude = assignments.empty? ? "" : "#{assignments.join("\n")}\n"
      "\n  # auto-generated attribute hash method\n  def #{method_name}(#{params.join(", ")})\n#{prelude}    _hash = { #{inner} }\n    _hash.select { |k, v| v }.keys.join(\" \")\n  end\n"
    end
  end
end
