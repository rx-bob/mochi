# typed: strict

require "sorbet-runtime"

module Mochi
  module Generated
    class MochiRbFragment
      extend T::Sig
      sig { returns(String) }
      def self.get_ruby_code
<<'MOCHI_RUBY_SOURCE'
class Mochi

  def self.interval(proc, time_ms)
    `setInterval(#{proc}, #{time_ms})`
  end

  def self.timeout(proc, time_ms)
    `setTimeout(#{proc}, #{time_ms})`
  end

  def self.clear_interval(interval_id)
    `clearInterval(#{interval_id});`
  end

  def self.window()
    return `window`
  end

  def self.document()
    return `document`
  end

  def self.get_attr(component, name)
    `#{component}.element.getAttribute(#{name})`
  end

  # Host capabilities are implemented by the loader, not by Ruby. These
  # untyped stubs let `# typed: true` application code call them directly.
  def self.after(*args, &block); end
  def self.every(*args, &block); end
  def self.cancel_timer(*args); end

  def self.fetch(*args, &block); end
  def self.cancel_fetch(*args); end

  def self.subscribe(*args, &block); end
  def self.unsubscribe(*args); end
  def self.emit(*args); end
  def self.emit_child(*args); end
  def self.focus(*args); end
  def self.restore_focus(*args); end

  def self.navigate(*args); end
  def self.replace_route(*args); end
  def self.route_info(*args); end
  def self.route_subscribe(*args, &block); end

  def self.storage_get(*args); end
  def self.storage_set(*args); end
  def self.storage_remove(*args); end
  def self.storage_subscribe(*args, &block); end

  def self.raw(*args); end
  def self.host_async(*args, &block); end
end
MOCHI_RUBY_SOURCE
      end
    end
  end
end
