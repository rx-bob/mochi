# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class MochiLayoutRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
# Ref-based geometry arrives through the usual {ok, value, error} callback.
class MochiLayout
  def self.measure(reference, callback)
    Mochi.host_async("layout", "measure", [reference], callback)
  end

  def self.observe(reference, callback)
    Mochi.host_async("layout", "observe", [reference], callback)
  end

  def self.cancel(reference)
    Mochi.host_async("layout", "cancel", [reference], "")
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
