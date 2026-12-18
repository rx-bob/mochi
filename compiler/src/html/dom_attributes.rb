# typed: strict

require "sorbet-runtime"
require_relative "html_dom"

module Mochi
  # Reads DOM attributes by their qualified names. Mochi::HtmlDom preserves SVG
  # casing (for example `viewBox` and `markerWidth`) in its attribute map.
  module DomAttributes
    extend T::Sig

    sig { params(node: Mochi::HtmlDom::Node).returns(T::Hash[String, String]) }
    def self.read(node)
      result = T.let({}, T::Hash[String, String])
      return result unless node.element?

      node.attributes.each do |name, attribute|
        result[name] = attribute.value
      end
      result
    end
  end
end
