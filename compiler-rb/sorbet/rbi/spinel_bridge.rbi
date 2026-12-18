# Spinel FFI DSL and compat_rt.c declarations for Sorbet checking.
class Module
  def ffi_func(name, args, ret, **opts); end
end

module Mochi
  module Compat
    module SocketBridge
      def self.mochi_tcp_listen(host, port); end
      def self.mochi_tcp_addr_family(fd); end
      def self.mochi_tcp_addr_port(fd); end
      def self.mochi_tcp_addr_ip(fd); end
      def self.mochi_tcp_accept(fd); end
      def self.mochi_tcp_read_line(fd); end
      def self.mochi_tcp_write_all(fd, data, len); end
      def self.mochi_tcp_close(fd); end
      def self.mochi_compat_last_errno; end
      def self.mochi_compat_strerror(err); end
      def self.mochi_cstr_copy(ptr); end
      def self.mochi_free_ptr(ptr); end
    end
  end
end
