# typed: true

require "sorbet-runtime"

module Mochi
  class RiteDebugInfo
    extend T::Sig
    sig { params(bytes: String).void }
    def initialize(bytes); @bytes = bytes.b; @at = 20; end

    sig { params(irep: Integer, pc: Integer).returns(T.nilable(Integer)) }
    def line_for(irep, pc)
      while @at + 8 <= @bytes.bytesize
        start = @at
        name = @bytes.byteslice(@at, 4).to_s
        @at += 4
        size = u32
        return nil if size < 8 || size > @bytes.bytesize - start
        return debug_line(irep, pc, start + size) if name == "DBG\0"
        @at = start + size
      end
      nil
    end

    sig { params(bytes: String, irep: Integer, pc: Integer).returns(T.nilable(Integer)) }
    def self.line_for(bytes, irep, pc) = new(bytes).line_for(irep, pc)

    private

    sig { params(irep: Integer, pc: Integer, section_end: Integer).returns(T.nilable(Integer)) }
    def debug_line(irep, pc, section_end)
      u16.times { skip(u16) }
      irep.times do
        start = @at
        size = u32
        return nil if size < 6 || size > section_end - start
        @at = start + size
      end
      start = @at
      size = u32
      return nil if size < 6 || size > section_end - start
      result = T.let(nil, T.nilable(Integer))
      u16.times do
        first_pc = u32
        u16
        count = u32
        type = u8
        case type
        when 0
          count.times do |index|
            line = u16
            result = line if first_pc + index == pc
          end
        when 1
          count.times do
            entry_pc = u32
            line = u16
            result = line if entry_pc <= pc
          end
        when 2
          finish = @at + count
          entry_pc = 0
          line = 0
          while @at < finish
            entry_pc = (entry_pc + packed) & 0xffff_ffff
            line = (line + packed) & 0xffff_ffff
            result = line if entry_pc <= pc
          end
        else
          return nil
        end
      end
      result
    end

    sig { params(count: Integer).void }
    def skip(count)
      raise "Truncated RITE debug data" if count.negative? || count > @bytes.bytesize - @at
      @at += count
    end

    sig { returns(Integer) }
    def u8; skip(1); T.must(@bytes.getbyte(@at - 1)); end
    sig { returns(Integer) }
    def u16; (u8 << 8) | u8; end
    sig { returns(Integer) }
    def u32; (u16 << 16) | u16; end

    sig { returns(Integer) }
    def packed
      result = 0
      5.times do |index|
        byte = u8
        result |= (byte & 0x7f) << (index * 7)
        return result if byte < 0x80
      end
      raise "Invalid RITE debug integer"
    end
  end
end
