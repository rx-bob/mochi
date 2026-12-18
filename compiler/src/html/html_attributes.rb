# typed: strict

require "sorbet-runtime"

module Mochi
  class HtmlAttributes
    extend T::Sig
    BOOLEAN_ATTRIBUTES = T.let(%w[allowfullscreen async autofocus autoplay checked controls default defer disabled formnovalidate hidden inert ismap itemscope loop multiple muted nomodule novalidate open playsinline readonly required reversed selected].freeze, T::Array[String])
    TEXTUAL_PREFIXES = T.let(["aria-", "data-"].freeze, T::Array[String])
    sig { params(name: String).returns(String) }
    def self.kind(name)
      normalized = name.downcase
      return "text" if TEXTUAL_PREFIXES.any? { |prefix| normalized.start_with?(prefix) }
      BOOLEAN_ATTRIBUTES.include?(normalized) ? "boolean" : "text"
    end
  end
end
