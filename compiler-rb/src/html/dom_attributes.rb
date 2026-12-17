# typed: strict

require "sorbet-runtime"
require "nokolexbor"

module Mochi
  # Reads DOM attributes by their qualified names. Nokolexbor preserves SVG
  # casing (for example `viewBox` and `markerWidth`) in its attribute map.
  module DomAttributes
    extend T::Sig

    sig { params(node: Nokolexbor::Node).returns(T::Hash[String, String]) }
    def self.read(node)
      result = T.let({}, T::Hash[String, String])
      return result if T.unsafe(node).name.start_with?("_")

      node.attributes.each do |name, attribute|
        result[name] = attribute.value.to_s
      end
      result
    end
  end
end
