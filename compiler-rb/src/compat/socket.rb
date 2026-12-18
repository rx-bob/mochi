# typed: strict

require "sorbet-runtime"

module Mochi
  module Compat
    module SocketLoader
      extend T::Sig

      sig { returns(T::Boolean) }
      def self.load_cruby_socket!
        return false unless RUBY_ENGINE == "ruby"

        compat_dir = File.realpath(__dir__.to_s)
        $LOAD_PATH.each do |entry|
          entry_str = entry.to_s
          next unless File.directory?(entry_str)
          dir = File.realpath(entry_str)
          next if dir == compat_dir

          candidate = File.join(dir, "socket.rb")
          if File.file?(candidate)
            require(candidate)
            return true
          end
        end
        false
      end
    end

    # POSIX TCP bridge hook wired to `spinel/compat_rt.c` under Spinel.
    module SocketBridge
      extend T::Sig

      if RUBY_ENGINE == "spinel"
        ffi_func :mochi_tcp_listen, [:str, :int], :int
        ffi_func :mochi_tcp_addr_family, [:int], :str
        ffi_func :mochi_tcp_addr_port, [:int], :int
        ffi_func :mochi_tcp_addr_ip, [:int], :str
        ffi_func :mochi_tcp_accept, [:int], :int
        ffi_func :mochi_tcp_read_line, [:int], :ptr
        ffi_func :mochi_tcp_write_all, [:int, :binstr, :size_t], :long
        ffi_func :mochi_tcp_close, [:int], :int
        ffi_func :mochi_compat_last_errno, [], :int
        ffi_func :mochi_compat_strerror, [:int], :str
        ffi_func :mochi_cstr_copy, [:ptr], :str
        ffi_func :mochi_free_ptr, [:ptr], :void
      end

      sig { params(context: String).returns(T.noreturn) }
      def self.raise_sys_error!(context)
        err_no = SocketBridge.mochi_compat_last_errno
        err_no = 22 if err_no == 0
        msg = "#{SocketBridge.mochi_compat_strerror(err_no)} - #{context}"
        Kernel.raise SystemCallError.new(msg, err_no)
      end
      private_class_method :raise_sys_error!

      sig { params(host: String, port: Integer).returns(Integer) }
      def self.tcp_listen(host, port)
        if RUBY_ENGINE == "spinel"
          fd = SocketBridge.mochi_tcp_listen(host, port)
          raise_sys_error!("tcp_listen(#{host}:#{port})") if fd < 0
          return fd
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns([String, Integer, String, String]) }
      def self.tcp_addr(fd)
        if RUBY_ENGINE == "spinel"
          port = SocketBridge.mochi_tcp_addr_port(fd)
          raise_sys_error!("getsockname") if port < 0
          family = SocketBridge.mochi_tcp_addr_family(fd)
          ip = SocketBridge.mochi_tcp_addr_ip(fd)
          raise_sys_error!("getsockname") if ip.empty?
          return [family, port, ip, ip]
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns(Integer) }
      def self.tcp_accept(fd)
        if RUBY_ENGINE == "spinel"
          client_fd = SocketBridge.mochi_tcp_accept(fd)
          raise_sys_error!("accept") if client_fd < 0
          return client_fd
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns(T.nilable(String)) }
      def self.tcp_read_line(fd)
        if RUBY_ENGINE == "spinel"
          line_ptr = SocketBridge.mochi_tcp_read_line(fd)
          if line_ptr.nil?
            err_no = SocketBridge.mochi_compat_last_errno
            raise_sys_error!("recv") if err_no != 0
            return nil
          end

          begin
            return SocketBridge.mochi_cstr_copy(line_ptr)
          ensure
            SocketBridge.mochi_free_ptr(line_ptr)
          end
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer, data: String).returns(Integer) }
      def self.tcp_write_all(fd, data)
        if RUBY_ENGINE == "spinel"
          written = SocketBridge.mochi_tcp_write_all(fd, data, data.bytesize)
          raise_sys_error!("send") if written < 0
          return written
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).void }
      def self.tcp_close(fd)
        if RUBY_ENGINE == "spinel"
          if SocketBridge.mochi_tcp_close(fd) != 0
            raise_sys_error!("close")
          end
          return
        end

        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end
    end

    module TcpSocketMethods
      extend T::Sig

      SOCKET_FDS = T.let({}, T::Hash[Integer, Integer])

      sig { params(fd: Integer).void }
      def initialize(fd)
        SOCKET_FDS[T.unsafe(self).object_id] = fd
      end

      sig { returns(T.nilable(String)) }
      def gets
        fd = SOCKET_FDS[T.unsafe(self).object_id]
        Kernel.raise IOError, "closed stream" unless fd
        SocketBridge.tcp_read_line(fd)
      end

      sig { params(data: String).returns(Integer) }
      def write(data)
        fd = SOCKET_FDS[T.unsafe(self).object_id]
        Kernel.raise IOError, "closed stream" unless fd
        SocketBridge.tcp_write_all(fd, data)
      end

      sig { returns(T::Boolean) }
      def closed?
        !SOCKET_FDS.key?(T.unsafe(self).object_id)
      end

      sig { returns(NilClass) }
      def close
        fd = SOCKET_FDS.delete(T.unsafe(self).object_id)
        return nil unless fd
        SocketBridge.tcp_close(fd)
        nil
      end
    end

    module TcpServerMethods
      extend T::Sig

      SERVER_FDS = T.let({}, T::Hash[Integer, Integer])

      sig { params(host_or_port: T.any(String, Integer), port: T.nilable(Integer)).void }
      def initialize(host_or_port, port = nil)
        if host_or_port.is_a?(Integer) && port.nil?
          host = "0.0.0.0"
          bind_port = host_or_port
        else
          host = host_or_port.to_s
          bind_port = T.must(port)
        end
        SERVER_FDS[T.unsafe(self).object_id] = SocketBridge.tcp_listen(host, bind_port)
      end

      sig { returns([String, Integer, String, String]) }
      def addr
        fd = SERVER_FDS[T.unsafe(self).object_id]
        Kernel.raise IOError, "closed stream" unless fd
        SocketBridge.tcp_addr(fd)
      end

      sig { returns(::TCPSocket) }
      def accept
        fd = SERVER_FDS[T.unsafe(self).object_id]
        Kernel.raise IOError, "closed stream" unless fd
        T.cast(T.unsafe(::TCPSocket).new(SocketBridge.tcp_accept(fd)), ::TCPSocket)
      end

      sig { returns(T::Boolean) }
      def closed?
        !SERVER_FDS.key?(T.unsafe(self).object_id)
      end

      sig { returns(NilClass) }
      def close
        fd = SERVER_FDS.delete(T.unsafe(self).object_id)
        return nil unless fd
        SocketBridge.tcp_close(fd)
        nil
      end
    end
  end
end

if RUBY_ENGINE == "spinel" || !Mochi::Compat::SocketLoader.load_cruby_socket!
  unless Object.const_defined?(:TCPSocket, false)
    class TCPSocket
      include Mochi::Compat::TcpSocketMethods
    end
  end

  unless Object.const_defined?(:TCPServer, false)
    class TCPServer
      include Mochi::Compat::TcpServerMethods
    end
  end
end
