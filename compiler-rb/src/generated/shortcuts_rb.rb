# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class MochiShortcutsRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
class MochiShortcuts
  # Returns a mount-owned cleanup token. Successful registration does not
  # invoke the callback; matched keys and registration errors do.
  def self.register(key, callback, options = {})
    Mochi.host_async("shortcuts", "register", [key, options], callback)
  end

  def self.cancel(token)
    Mochi.host_async("shortcuts", "cancel", [token], "")
  end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
