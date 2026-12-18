# typed: strict

require "prism"
require "sorbet-runtime"
require_relative "prism_adapter"

module Mochi
  module TreeSitter
    Point = PrismAdapter::Point
    Node = PrismAdapter::Node
    Tree = PrismAdapter::Tree
    RubyParser = PrismAdapter::RubyParser
  end
end
