# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class JSONRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
# Bounded UTF-8 JSON, implemented directly in the VM to preserve signed64 integers.
module JSON
  def self.parse(text)
    Mochi.json_parse(text)
  end

  def self.generate(value)
    Mochi.json_generate(value)
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
