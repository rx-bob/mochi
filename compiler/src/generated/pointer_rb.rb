# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class MochiPointerRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
# Pointer identity and capture for component-owned event targets.
class MochiPointer
  def self.capture(pointer_id, reference = nil)
    Mochi.pointer_capture(pointer_id, reference)
  end

  def self.release(pointer_id, reference = nil)
    Mochi.pointer_release(pointer_id, reference)
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
