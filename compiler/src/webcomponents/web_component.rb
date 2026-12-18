# typed: true

module Mochi
  class WebComponent
    extend T::Sig
    attr_accessor :name, :js_code

    sig { params(name: String, js_code: String).void }
    def initialize(name:, js_code:)
      @name, @js_code = name, js_code
    end

    sig { returns(String) }
    def to_s
      "WebComponent(name: #{@name}, js_code: #{@js_code})"
    end
  end
end
