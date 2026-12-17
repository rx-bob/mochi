# typed: strict

require "sorbet-runtime"
require_relative "../html/template_expression"

module Mochi
  module Lint
    class DecodedTemplate
      extend T::Sig
      sig { returns(String) }; attr_reader :text
      sig { returns(T::Array[Integer]) }; attr_reader :source_offsets

      sig { params(text: String, source_offsets: T::Array[Integer]).void }
      def initialize(text, source_offsets)
        @text = T.let(text, String)
        @source_offsets = T.let(source_offsets, T::Array[Integer])
      end

      sig { params(offset: Integer).returns(Integer) }
      def source_offset(offset)
        @source_offsets.fetch(offset.clamp(0, @source_offsets.length - 1))
      end
    end

    module TemplateSource
      extend T::Sig

      sig { params(raw: String, single_quoted: T::Boolean).returns(DecodedTemplate) }
      def self.decode(raw, single_quoted: false)
        ranges = begin
          TemplateExpressionParser.new.scan(raw, "template", validate: false)
        rescue TemplateExpressionError
          []
        end
        range_index = 0
        output = T.let([], T::Array[Integer])
        offsets = T.let([], T::Array[Integer])
        index = 0
        append = lambda do |byte, source|
          output << byte
          offsets << source
        end

        while index < raw.bytesize
          while range_index < ranges.length && index >= T.must(ranges[range_index]).template_end
            range_index += 1
          end
          expression = ranges[range_index]
          if expression && index >= expression.template_start && index < expression.template_end
            append.call(raw.getbyte(index), index)
            index += 1
            next
          end

          byte = T.must(raw.getbyte(index))
          unless byte == 92 && index + 1 < raw.bytesize
            append.call(byte, index)
            index += 1
            next
          end

          escaped = T.must(raw.getbyte(index + 1))
          if single_quoted
            if escaped == 92 || escaped == 39
              append.call(escaped, index + 1)
              index += 2
            else
              append.call(byte, index)
              index += 1
            end
            next
          end

          case escaped
          when 10
            index += 2
          when 13
            index += raw.getbyte(index + 2) == 10 ? 3 : 2
          when 110, 116, 114, 102, 98, 97, 101, 115
            decoded = {110 => 10, 116 => 9, 114 => 13, 102 => 12, 98 => 8, 97 => 7, 101 => 27, 115 => 32}.fetch(escaped)
            append.call(decoded, index)
            index += 2
          when 120
            value, consumed = decode_hex(raw, index + 2, 2)
            if consumed.positive?
              append.call(value & 0xFF, index)
              index += 2 + consumed
            else
              append.call(escaped, index + 1)
              index += 2
            end
          when 117
            value, consumed = decode_unicode(raw, index + 2)
            if consumed.positive? && valid_unicode?(value)
              [value].pack("U").bytes.each { |part| append.call(part, index) }
              index += 2 + consumed
            else
              append.call(escaped, index + 1)
              index += 2
            end
          when 48..55
            value = 0
            consumed = 0
            while consumed < 3 && index + 1 + consumed < raw.bytesize
              digit = T.must(raw.getbyte(index + 1 + consumed))
              break unless (48..55).cover?(digit)
              value = value * 8 + digit - 48
              consumed += 1
            end
            append.call(value & 0xFF, index)
            index += 1 + consumed
          else
            append.call(escaped, index + 1)
            index += 2
          end
        end

        offsets << raw.bytesize
        DecodedTemplate.new(output.pack("C*").force_encoding(Encoding::UTF_8), offsets)
      end

      sig { params(raw: String, start: Integer, limit: Integer).returns([Integer, Integer]) }
      def self.decode_hex(raw, start, limit)
        value = 0
        consumed = 0
        while consumed < limit && start + consumed < raw.bytesize
          digit = hex_value(T.must(raw.getbyte(start + consumed)))
          break unless digit
          value = value * 16 + digit
          consumed += 1
        end
        [value, consumed]
      end

      sig { params(raw: String, start: Integer).returns([Integer, Integer]) }
      def self.decode_unicode(raw, start)
        if raw.getbyte(start) == 123
          value = 0
          consumed = 0
          while start + consumed + 1 < raw.bytesize
            byte = T.must(raw.getbyte(start + consumed + 1))
            break if byte == 125
            digit = hex_value(byte)
            return [0, 0] unless digit
            value = value * 16 + digit
            consumed += 1
          end
          return [0, 0] if consumed.zero? || start + consumed + 1 >= raw.bytesize
          [value, consumed + 2]
        else
          decode_hex(raw, start, 4)
        end
      end

      sig { params(value: Integer).returns(T::Boolean) }
      def self.valid_unicode?(value)
        value >= 0 && value <= 0x10FFFF && !(0xD800..0xDFFF).cover?(value)
      end

      sig { params(byte: Integer).returns(T.nilable(Integer)) }
      def self.hex_value(byte)
        case byte
        when 48..57 then byte - 48
        when 65..70 then byte - 65 + 10
        when 97..102 then byte - 97 + 10
        end
      end
    end
  end
end
