Boolean = T.type_alias { T::Boolean }

class Class
  def prop(name, type, required: false, default: nil); end
  def event(name, **payload); end
end

module Mochi
  def self.emit_child(event_name, payload = {}); end
  def self.emit(event_name, payload = {}); end
  def self.after(delay_ms, callback); end
  def self.every(delay_ms, callback); end
  def self.cancel_timer(handle); end
  def self.subscribe(event_name, callback); end
  def self.unsubscribe(event_name, callback); end
  def self.focus(name); end
  def self.restore_focus; end
  def self.fetch(url, options = {}, callback = nil); end
  def self.cancel_fetch(handle); end
  def self.storage_subscribe(key, callback); end
  def self.host_async(capability, operation, args, callback); end
end

module MochiIcons
  def self.icon(name); end
end
