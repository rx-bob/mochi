# typed: strict

require "sorbet-runtime"

module Mochi
  module Compat
    module SocketLoader
      extend T::Sig

      sig { returns(T::Boolean) }
      def self.load_cruby_socket!
        return false unless RUBY_ENGINE == "ruby"

        compat_dir = File.expand_path(__dir__.to_s)
        $LOAD_PATH.each do |entry|
          dir = File.expand_path(entry.to_s)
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

    # POSIX TCP bridge hook; E6.S1 wires Spinel's compat_rt.c primitives here.
    module SocketBridge
      extend T::Sig

      sig { params(host: String, port: Integer).returns(Integer) }
      def self.tcp_listen(host, port)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns([String, Integer, String, String]) }
      def self.tcp_addr(fd)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns(Integer) }
      def self.tcp_accept(fd)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).returns(T.nilable(String)) }
      def self.tcp_read_line(fd)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer, data: String).returns(Integer) }
      def self.tcp_write_all(fd, data)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end

      sig { params(fd: Integer).void }
      def self.tcp_close(fd)
        Kernel.raise NotImplementedError, "POSIX TCP bridge is not available on #{RUBY_ENGINE}"
      end
    end

    module TcpSocketMethods
      extend T::Sig

      sig { params(fd: Integer).void }
      def initialize(fd)
        @fd = T.let(fd, Integer)
        @closed = T.let(false, T::Boolean)
      end

      sig { returns(T.nilable(String)) }
      def gets
        Kernel.raise IOError, "closed stream" if @closed
        SocketBridge.tcp_read_line(@fd)
      end

      sig { params(data: String).returns(Integer) }
      def write(data)
        Kernel.raise IOError, "closed stream" if @closed
        SocketBridge.tcp_write_all(@fd, data)
      end

      sig { returns(T::Boolean) }
      def closed?
        @closed
      end

      sig { returns(NilClass) }
      def close
        return nil if @closed
        @closed = true
        SocketBridge.tcp_close(@fd)
        nil
      end
    end

    module TcpServerMethods
      extend T::Sig

      sig { params(host_or_port: T.any(String, Integer), port: T.nilable(Integer)).void }
      def initialize(host_or_port, port = nil)
        if host_or_port.is_a?(Integer) && port.nil?
          host = "0.0.0.0"
          bind_port = host_or_port
        else
          host = host_or_port.to_s
          bind_port = T.must(port)
        end
        @fd = T.let(SocketBridge.tcp_listen(host, bind_port), Integer)
        @closed = T.let(false, T::Boolean)
      end

      sig { returns([String, Integer, String, String]) }
      def addr
        Kernel.raise IOError, "closed stream" if @closed
        SocketBridge.tcp_addr(@fd)
      end

      sig { returns(::TCPSocket) }
      def accept
        Kernel.raise IOError, "closed stream" if @closed
        T.cast(T.unsafe(::TCPSocket).new(SocketBridge.tcp_accept(@fd)), ::TCPSocket)
      end

      sig { returns(T::Boolean) }
      def closed?
        @closed
      end

      sig { returns(NilClass) }
      def close
        return nil if @closed
        @closed = true
        SocketBridge.tcp_close(@fd)
        nil
      end
    end
  end
end

unless Mochi::Compat::SocketLoader.load_cruby_socket!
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
