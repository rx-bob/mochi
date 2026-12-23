# typed: strict

require "sorbet-runtime"
require_relative "../tree-sitter/class_extractor"

module Mochi
  class InjectUtils
    extend T::Sig
    sig { params(source: String, class_name: String).returns(T.nilable(Integer)) }
    def self.find_class_end_line_start(source, class_name)
      end_byte = if RUBY_ENGINE == "spinel"
                   found = Prism::Bridge.mochi_prism_find_class_end(source, source.bytesize, class_name)
                   found >= 0 ? found : nil
                 else
                   declaration = TreeSitter::ClassExtractor.extract_class_decls(source).find { |item| item.name == class_name }
                   declaration&.end_byte
                 end
      return nil unless end_byte
      ending = end_byte - 3
      return nil if ending.negative? || source.byteslice(ending, 3) != "end"
      before = source.byteslice(0, [ending, 0].max).to_s
      newline = before.b.rindex("\n")
      newline ? newline + 1 : 0
    end

    sig { params(source: String, position: Integer, code: String).returns(String) }
    def self.insert_code(source, position, code)
      return source if position.negative? || position > source.bytesize
      source.byteslice(0, position).to_s + code + source.byteslice(position, source.bytesize - position).to_s
    end
  end
end
