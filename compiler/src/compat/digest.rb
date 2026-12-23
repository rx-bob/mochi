# typed: ignore

module Digest
  if RUBY_ENGINE == "spinel"
    module SpinelBridge
      ffi_func :mochi_sha256_hex, [:binstr, :size_t], :str
      ffi_func :mochi_sha256_file_hex, [:str], :str
      ffi_func :mochi_sha1_hex, [:binstr, :size_t], :str
      ffi_func :mochi_sha1_file_hex, [:str], :str
      ffi_func :mochi_sha256_new, [], :ptr
      ffi_func :mochi_sha256_update, [:ptr, :binstr, :size_t], :void
      ffi_func :mochi_sha256_update_file, [:ptr, :str], :int
      ffi_func :mochi_sha256_hexdigest, [:ptr], :str
      ffi_func :mochi_sha256_reset, [:ptr], :void
      ffi_func :mochi_sha256_free, [:ptr], :void
    end
  end

  class Base
    HEX_CHARS = %w[0 1 2 3 4 5 6 7 8 9 a b c d e f].freeze
    FILE_CHUNK_SIZE = 65_536

    def initialize
      @h = initial_state.dup
      @buffer = "".b
      @total_bytes = 0
      @w = Array.new(schedule_size, 0)
    end

    def reset
      init = initial_state
      i = 0
      while i < init.length
        @h[i] = init[i]
        i += 1
      end
      @buffer.clear
      @total_bytes = 0
      self
    end

    def update(data)
      raise TypeError, "no implicit conversion of #{data.class} into String" unless data.is_a?(String)

      bytes = data.bytesize
      return self if bytes == 0

      @total_bytes += bytes
      offset = 0

      unless @buffer.empty?
        need = 64 - @buffer.bytesize
        if bytes < need
          @buffer << data.b
          return self
        end
        @buffer << data.byteslice(0, need).b
        compress(@h, @buffer, 0)
        @buffer.clear
        offset = need
      end

      while offset + 64 <= bytes
        compress(@h, data, offset)
        offset += 64
      end

      if offset < bytes
        @buffer << data.byteslice(offset, bytes - offset).b
      end

      self
    end

    alias << update

    def digest
      words = finish
      out = "".b
      i = 0
      while i < words.length
        w = words[i]
        out << ((w >> 24) & 0xff)
        out << ((w >> 16) & 0xff)
        out << ((w >> 8) & 0xff)
        out << (w & 0xff)
        i += 1
      end
      out
    end

    def hexdigest
      words = finish
      out = +""
      i = 0
      while i < words.length
        w = words[i]
        out << HEX_CHARS[(w >> 28) & 0xf]
        out << HEX_CHARS[(w >> 24) & 0xf]
        out << HEX_CHARS[(w >> 20) & 0xf]
        out << HEX_CHARS[(w >> 16) & 0xf]
        out << HEX_CHARS[(w >> 12) & 0xf]
        out << HEX_CHARS[(w >> 8) & 0xf]
        out << HEX_CHARS[(w >> 4) & 0xf]
        out << HEX_CHARS[w & 0xf]
        i += 1
      end
      out
    end

    alias to_s hexdigest

    def self.digest(data)
      new.update(data).digest
    end

    def self.hexdigest(data)
      new.update(data).hexdigest
    end

    def self.file(path)
      resolved = path.respond_to?(:to_path) ? path.to_path : path.to_s
      instance = new
      File.open(resolved, "rb") do |io|
        chunk = "".b
        while io.read(FILE_CHUNK_SIZE, chunk)
          instance.update(chunk)
        end
      end
      instance
    end

    private

    def finish
      state = @h.dup
      tail = @buffer.dup
      tail << 0x80
      while (tail.bytesize % 64) != 56
        tail << 0x00
      end

      bit_len = @total_bytes * 8
      hi = (bit_len >> 32) & 0xFFFFFFFF
      lo = bit_len & 0xFFFFFFFF
      tail << ((hi >> 24) & 0xff) << ((hi >> 16) & 0xff) << ((hi >> 8) & 0xff) << (hi & 0xff)
      tail << ((lo >> 24) & 0xff) << ((lo >> 16) & 0xff) << ((lo >> 8) & 0xff) << (lo & 0xff)

      offset = 0
      total = tail.bytesize
      while offset < total
        compress(state, tail, offset)
        offset += 64
      end
      state
    end
  end

  class SHA1 < Base
    INITIAL_H = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0].freeze

    if RUBY_ENGINE == "spinel"
      def self.hexdigest(data)
        raise TypeError, "no implicit conversion of #{data.class} into String" unless data.is_a?(String)
        SpinelBridge.mochi_sha1_hex(data, data.bytesize)
      end

      def self.file(path)
        resolved = path.respond_to?(:to_path) ? path.to_path : path.to_s
        hex = SpinelBridge.mochi_sha1_file_hex(resolved)
        raise SystemCallError.new(resolved, 2) if hex.empty?
        PrecomputedDigest.new(hex)
      end
    end

    private

    def initial_state
      INITIAL_H
    end

    def schedule_size
      80
    end

    def compress(state, block, offset)
      w = @w
      i = 0
      while i < 16
        j = offset + (i * 4)
        w[i] = (block.getbyte(j) << 24) | (block.getbyte(j + 1) << 16) | (block.getbyte(j + 2) << 8) | block.getbyte(j + 3)
        i += 1
      end
      while i < 80
        x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
        w[i] = ((x << 1) | (x >> 31)) & 0xFFFFFFFF
        i += 1
      end

      a = state[0]
      b = state[1]
      c = state[2]
      d = state[3]
      e = state[4]

      i = 0
      while i < 80
        if i < 20
          f = (b & c) | ((b ^ 0xFFFFFFFF) & d)
          k = 0x5A827999
        elsif i < 40
          f = b ^ c ^ d
          k = 0x6ED9EBA1
        elsif i < 60
          f = (b & c) | (b & d) | (c & d)
          k = 0x8F1BBCDC
        else
          f = b ^ c ^ d
          k = 0xCA62C1D6
        end

        rot5 = ((a << 5) | (a >> 27)) & 0xFFFFFFFF
        temp = (rot5 + f + e + k + w[i]) & 0xFFFFFFFF
        e = d
        d = c
        c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF
        b = a
        a = temp
        i += 1
      end

      state[0] = (state[0] + a) & 0xFFFFFFFF
      state[1] = (state[1] + b) & 0xFFFFFFFF
      state[2] = (state[2] + c) & 0xFFFFFFFF
      state[3] = (state[3] + d) & 0xFFFFFFFF
      state[4] = (state[4] + e) & 0xFFFFFFFF
    end
  end

  class PrecomputedDigest
    def initialize(hex)
      @hex = hex
    end

    def hexdigest
      @hex
    end

    alias to_s hexdigest
  end

  class SHA256 < Base
    if RUBY_ENGINE == "spinel"
      def initialize
        @ctx = SpinelBridge.mochi_sha256_new
      end

      def reset
        SpinelBridge.mochi_sha256_reset(@ctx)
        self
      end

      def update(data)
        raise TypeError, "no implicit conversion of #{data.class} into String" unless data.is_a?(String)
        SpinelBridge.mochi_sha256_update(@ctx, data, data.bytesize) unless data.bytesize == 0
        self
      end

      alias << update

      def update_file(path)
        rc = SpinelBridge.mochi_sha256_update_file(@ctx, path.to_s)
        raise SystemCallError.new(path.to_s, 2) if rc != 0
        self
      end

      def hexdigest
        SpinelBridge.mochi_sha256_hexdigest(@ctx)
      end

      def close
        if @ctx
          SpinelBridge.mochi_sha256_free(@ctx)
          @ctx = nil
        end
      end

      alias to_s hexdigest

      def self.hexdigest(data)
        raise TypeError, "no implicit conversion of #{data.class} into String" unless data.is_a?(String)
        SpinelBridge.mochi_sha256_hex(data, data.bytesize)
      end

      def self.file(path)
        resolved = path.respond_to?(:to_path) ? path.to_path : path.to_s
        hex = SpinelBridge.mochi_sha256_file_hex(resolved)
        raise SystemCallError.new(resolved, 2) if hex.empty?
        PrecomputedDigest.new(hex)
      end
    end

    INITIAL_H = [
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ].freeze

    K = [
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ].freeze

    private

    def initial_state
      INITIAL_H
    end

    def schedule_size
      64
    end

    def compress(state, block, offset)
      w = @w
      i = 0
      while i < 16
        j = offset + (i * 4)
        w[i] = (block.getbyte(j) << 24) | (block.getbyte(j + 1) << 16) | (block.getbyte(j + 2) << 8) | block.getbyte(j + 3)
        i += 1
      end
      while i < 64
        v15 = w[i - 15]
        s0 = (((v15 >> 7) | (v15 << 25)) ^ ((v15 >> 18) | (v15 << 14)) ^ (v15 >> 3)) & 0xFFFFFFFF
        v2 = w[i - 2]
        s1 = (((v2 >> 17) | (v2 << 15)) ^ ((v2 >> 19) | (v2 << 13)) ^ (v2 >> 10)) & 0xFFFFFFFF
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF
        i += 1
      end

      a = state[0]
      b = state[1]
      c = state[2]
      d = state[3]
      e = state[4]
      f = state[5]
      g = state[6]
      h = state[7]

      i = 0
      while i < 64
        s1 = (((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))) & 0xFFFFFFFF
        ch = (e & f) ^ ((e ^ 0xFFFFFFFF) & g)
        temp1 = (h + s1 + ch + K[i] + w[i]) & 0xFFFFFFFF
        s0 = (((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))) & 0xFFFFFFFF
        maj = (a & b) ^ (a & c) ^ (b & c)
        temp2 = (s0 + maj) & 0xFFFFFFFF

        h = g
        g = f
        f = e
        e = (d + temp1) & 0xFFFFFFFF
        d = c
        c = b
        b = a
        a = (temp1 + temp2) & 0xFFFFFFFF
        i += 1
      end

      state[0] = (state[0] + a) & 0xFFFFFFFF
      state[1] = (state[1] + b) & 0xFFFFFFFF
      state[2] = (state[2] + c) & 0xFFFFFFFF
      state[3] = (state[3] + d) & 0xFFFFFFFF
      state[4] = (state[4] + e) & 0xFFFFFFFF
      state[5] = (state[5] + f) & 0xFFFFFFFF
      state[6] = (state[6] + g) & 0xFFFFFFFF
      state[7] = (state[7] + h) & 0xFFFFFFFF
    end
  end
end
