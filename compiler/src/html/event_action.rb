# typed: strict

require "sorbet-runtime"
require_relative "event_argument"

module Mochi
  class EventAction
    extend T::Sig
    sig { returns(String) }; attr_reader :kind
    sig { returns(String) }; attr_reader :target
    sig { returns(T.nilable(String)) }; attr_reader :property
    sig { returns(T::Array[EventArgumentDescriptor]) }; attr_reader :args
    sig { returns(T.untyped) }; attr_reader :span

    sig { params(kind: String, target: String, property: T.nilable(String), args: T::Array[EventArgumentDescriptor], span: T.untyped).void }
    def initialize(kind:, target:, property: nil, args: [], span: nil)
      @kind = T.let(kind, String)
      @target = T.let(target, String)
      @property = T.let(property, T.nilable(String))
      @args = T.let(args, T::Array[EventArgumentDescriptor])
      @span = T.let(span, T.untyped)
    end
  end
end
