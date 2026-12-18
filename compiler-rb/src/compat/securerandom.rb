# typed: ignore

module SecureRandom
  HEX_CHARS = %w[0 1 2 3 4 5 6 7 8 9 a b c d e f].freeze

  def self.random_bytes(n = nil)
    count = n.nil? ? 16 : n.to_int
    raise ArgumentError, "negative string size (or size too big)" if count < 0
    return "".b if count == 0

    out = "".b
    File.open("/dev/urandom", "rb") do |io|
      while out.bytesize < count
        chunk = io.read(count - out.bytesize)
        raise "Unable to read #{count} bytes from /dev/urandom" if chunk.nil? || chunk.empty?
        out << chunk
      end
    end
    out
  end

  def self.hex(n = nil)
    bytes = random_bytes(n)
    out = +""
    i = 0
    len = bytes.bytesize
    while i < len
      b = bytes.getbyte(i)
      out << HEX_CHARS[(b >> 4) & 0xf]
      out << HEX_CHARS[b & 0xf]
      i += 1
    end
    out
  end
end
