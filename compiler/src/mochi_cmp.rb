# typed: strict

require "sorbet-runtime"
require_relative "webcomponents/resource_manifest"

module Mochi
  class TranspileFileResult
    extend T::Sig
    sig { returns(T::Array[MochiComponent]) }
    attr_reader :components
    sig { returns(T.nilable(HelperUnit)) }
    attr_reader :helper
    sig { returns(T.nilable(String)) }
    attr_accessor :cached_imports_and_symbols
    sig { params(components: T::Array[MochiComponent], helper: T.nilable(HelperUnit)).void }
    def initialize(components, helper)
      @components = T.let(components, T::Array[MochiComponent])
      @helper = T.let(helper, T.nilable(HelperUnit))
      @cached_imports_and_symbols = T.let(nil, T.nilable(String))
    end
  end
end
