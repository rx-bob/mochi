# typed: ignore
# frozen_string_literal: true

# Pure-Ruby JSON shim matching the subset used by Mochi's Ruby compiler (`JSON.parse`,
# `JSON.generate`, `JSON.pretty_generate`, `JSON::ParserError`, and `#to_json`)
# with deterministic Hash key ordering and byte-for-byte CRuby parity.
module JSON
  class JSONError < StandardError; end
  class ParserError < JSONError; end
  class GeneratorError < JSONError; end

  MAX_NESTING = 100
  HEX_DIGITS = %w[0 1 2 3 4 5 6 7 8 9 a b c d e f].freeze

  class Parser
    def initialize(source, symbolize_names: false)
      raise ParserError, "source must be a String" unless source.is_a?(String)

      @src = source
      @len = source.bytesize
      @pos = 0
      @symbolize_names = symbolize_names
      @utf8_source = source.respond_to?(:encoding) && source.encoding == Encoding::UTF_8
    end

    def parse
      skip_ws
      parse_error("unexpected end of input") if @pos >= @len
      value = parse_value(0)
      skip_ws
      parse_error("unexpected trailing characters") if @pos < @len
      value
    end

    private

    def skip_ws
      while @pos < @len
        b = @src.getbyte(@pos)
        break unless b == 32 || b == 9 || b == 10 || b == 13

        @pos += 1
      end
    end

    def parse_value(depth)
      parse_error("nesting of #{depth} is too deep") if depth > MAX_NESTING
      parse_error("unexpected end of input") if @pos >= @len

      b = @src.getbyte(@pos)
      case b
      when 123 then parse_object(depth + 1) # '{'
      when 91  then parse_array(depth + 1)  # '['
      when 34  then parse_string            # '"'
      when 116 then parse_literal("true", true)
      when 102 then parse_literal("false", false)
      when 110 then parse_literal("null", nil)
      when 45, 48..57 then parse_number
      else
        parse_error("unexpected character")
      end
    end

    def parse_literal(expected, value)
      len = expected.bytesize
      unless @pos + len <= @len && @src.byteslice(@pos, len) == expected
        parse_error("unexpected token")
      end

      @pos += len
      value
    end

    def parse_object(depth)
      @pos += 1 # '{'
      skip_ws
      result = {}
      if @pos < @len && @src.getbyte(@pos) == 125 # '}'
        @pos += 1
        return result
      end

      loop do
        parse_error("expected object key string") unless @pos < @len && @src.getbyte(@pos) == 34
        key = parse_string
        key = key.to_sym if @symbolize_names
        skip_ws
        parse_error("expected ':' after object key") unless @pos < @len && @src.getbyte(@pos) == 58
        @pos += 1
        skip_ws
        result[key] = parse_value(depth)
        skip_ws
        parse_error("unterminated object") if @pos >= @len

        b = @src.getbyte(@pos)
        if b == 44 # ','
          @pos += 1
          skip_ws
        elsif b == 125 # '}'
          @pos += 1
          return result
        else
          parse_error("expected ',' or '}' in object")
        end
      end
    end

    def parse_array(depth)
      @pos += 1 # '['
      skip_ws
      result = []
      if @pos < @len && @src.getbyte(@pos) == 93 # ']'
        @pos += 1
        return result
      end

      loop do
        result << parse_value(depth)
        skip_ws
        parse_error("unterminated array") if @pos >= @len

        b = @src.getbyte(@pos)
        if b == 44 # ','
          @pos += 1
          skip_ws
        elsif b == 93 # ']'
          @pos += 1
          return result
        else
          parse_error("expected ',' or ']' in array")
        end
      end
    end

    def parse_string
      @pos += 1 # opening '"'
      start = @pos
      out = nil

      while @pos < @len
        b = @src.getbyte(@pos)
        if b == 34 # closing '"'
          if out.nil?
            res = slice_utf8(start, @pos)
          else
            out << slice_utf8(start, @pos) if @pos > start
            res = out
          end
          @pos += 1
          return res
        elsif b < 0x20
          parse_error("unescaped control character in string")
        elsif b == 92 # '\'
          out ||= +""
          out << slice_utf8(start, @pos) if @pos > start
          @pos += 1
          parse_error("unterminated escape sequence") if @pos >= @len
          decode_escape(out)
          start = @pos
        else
          @pos += 1
        end
      end

      parse_error("unterminated string")
    end

    def slice_utf8(start, finish)
      slice = @src.byteslice(start...finish).to_s
      if !@utf8_source && slice.respond_to?(:force_encoding)
        slice.force_encoding("UTF-8")
      end
      slice
    end

    def decode_escape(out)
      esc = @src.getbyte(@pos)
      @pos += 1
      case esc
      when 34  then out << '"'
      when 92  then out << "\\"
      when 47  then out << "/"
      when 98  then out << "\b"
      when 102 then out << "\f"
      when 110 then out << "\n"
      when 114 then out << "\r"
      when 116 then out << "\t"
      when 117
        cp = read_hex4
        if cp >= 0xD800 && cp <= 0xDBFF
          unless @pos + 2 <= @len && @src.getbyte(@pos) == 92 && @src.getbyte(@pos + 1) == 117
            parse_error("incomplete surrogate pair")
          end
          @pos += 2
          low = read_hex4
          unless low >= 0xDC00 && low <= 0xDFFF
            parse_error("invalid low surrogate")
          end
          cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00)
        elsif cp >= 0xDC00 && cp <= 0xDFFF
          parse_error("unpaired low surrogate")
        end
        append_utf8(out, cp)
      else
        parse_error("invalid escape sequence")
      end
    end

    def read_hex4
      parse_error("incomplete \\u escape") if @pos + 4 > @len
      value = 0
      4.times do
        b = @src.getbyte(@pos)
        @pos += 1
        nibble = if b >= 48 && b <= 57
                   b - 48
                 elsif b >= 65 && b <= 70
                   b - 55
                 elsif b >= 97 && b <= 102
                   b - 87
                 else
                   parse_error("invalid hex digit in \\u escape")
                 end
        value = (value << 4) | nibble
      end
      value
    end

    def append_utf8(out, cp)
      if cp <= 0x7F
        out << cp.chr
        return
      end

      bytes = +""
      bytes.force_encoding("ASCII-8BIT") if bytes.respond_to?(:force_encoding)
      if cp <= 0x7FF
        bytes << (0xC0 | (cp >> 6)).chr
        bytes << (0x80 | (cp & 0x3F)).chr
      elsif cp <= 0xFFFF
        bytes << (0xE0 | (cp >> 12)).chr
        bytes << (0x80 | ((cp >> 6) & 0x3F)).chr
        bytes << (0x80 | (cp & 0x3F)).chr
      else
        bytes << (0xF0 | (cp >> 18)).chr
        bytes << (0x80 | ((cp >> 12) & 0x3F)).chr
        bytes << (0x80 | ((cp >> 6) & 0x3F)).chr
        bytes << (0x80 | (cp & 0x3F)).chr
      end
      bytes.force_encoding("UTF-8") if bytes.respond_to?(:force_encoding)
      out << bytes
    end

    def parse_number
      start = @pos
      @pos += 1 if @src.getbyte(@pos) == 45 # '-'
      parse_error("invalid number") if @pos >= @len

      first = @src.getbyte(@pos)
      if first == 48 # '0'
        @pos += 1
        if @pos < @len
          nxt = @src.getbyte(@pos)
          parse_error("invalid number") if nxt >= 48 && nxt <= 57
        end
      elsif first >= 49 && first <= 57 # '1'..'9'
        @pos += 1
        while @pos < @len
          b = @src.getbyte(@pos)
          break unless b >= 48 && b <= 57

          @pos += 1
        end
      else
        parse_error("invalid number")
      end

      is_float = false
      if @pos < @len && @src.getbyte(@pos) == 46 # '.'
        is_float = true
        @pos += 1
        parse_error("invalid number") unless @pos < @len && @src.getbyte(@pos) >= 48 && @src.getbyte(@pos) <= 57
        while @pos < @len
          b = @src.getbyte(@pos)
          break unless b >= 48 && b <= 57

          @pos += 1
        end
      end

      if @pos < @len && (@src.getbyte(@pos) == 101 || @src.getbyte(@pos) == 69) # 'e' / 'E'
        is_float = true
        @pos += 1
        if @pos < @len && (@src.getbyte(@pos) == 43 || @src.getbyte(@pos) == 45) # '+' / '-'
          @pos += 1
        end
        parse_error("invalid number") unless @pos < @len && @src.getbyte(@pos) >= 48 && @src.getbyte(@pos) <= 57
        while @pos < @len
          b = @src.getbyte(@pos)
          break unless b >= 48 && b <= 57

          @pos += 1
        end
      end

      token = @src.byteslice(start...@pos).to_s
      is_float ? token.to_f : token.to_i
    end

    def parse_error(message)
      raise ParserError, "#{message} at byte #{@pos}"
    end
  end

  module Generator
    module_function

    def generate(value, pretty: false)
      out = +""
      write_value(value, out, pretty, 0)
      out
    end

    def write_value(value, out, pretty, depth)
      raise GeneratorError, "nesting of #{depth} is too deep" if depth > MAX_NESTING

      case value
      when NilClass
        out << "null"
      when TrueClass
        out << "true"
      when FalseClass
        out << "false"
      when Integer
        out << value.to_s
      when Float
        raise GeneratorError, "NaN not allowed in JSON" if value.nan?
        raise GeneratorError, "Infinity not allowed in JSON" if value.infinite?

        out << value.to_s
      when String
        write_string(value, out)
      when Symbol
        write_string(value.to_s, out)
      when Array
        write_array(value, out, pretty, depth)
      when Hash
        write_hash(value, out, pretty, depth)
      else
        write_string(value.to_s, out)
      end
    end

    def write_array(array, out, pretty, depth)
      if array.empty?
        out << "[]"
        return
      end

      if pretty
        out << "[\n"
        child_indent = "  " * (depth + 1)
        array.each_with_index do |item, index|
          out << ",\n" if index > 0
          out << child_indent
          write_value(item, out, true, depth + 1)
        end
        out << "\n" << ("  " * depth) << "]"
      else
        out << "["
        array.each_with_index do |item, index|
          out << "," if index > 0
          write_value(item, out, false, depth + 1)
        end
        out << "]"
      end
    end

    def write_hash(hash, out, pretty, depth)
      if hash.empty?
        out << "{}"
        return
      end

      if pretty
        out << "{\n"
        child_indent = "  " * (depth + 1)
        first = true
        hash.each do |key, val|
          out << ",\n" unless first
          first = false
          out << child_indent
          write_string(key.to_s, out)
          out << ": "
          write_value(val, out, true, depth + 1)
        end
        out << "\n" << ("  " * depth) << "}"
      else
        out << "{"
        first = true
        hash.each do |key, val|
          out << "," unless first
          first = false
          write_string(key.to_s, out)
          out << ":"
          write_value(val, out, false, depth + 1)
        end
        out << "}"
      end
    end

    def write_string(str, out)
      if str.respond_to?(:encoding) && str.encoding != Encoding::UTF_8
        str = str.dup.force_encoding("UTF-8")
      end
      out << '"'
      len = str.bytesize
      chunk_start = 0
      i = 0
      while i < len
        b = str.getbyte(i)
        if b == 34 || b == 92 || b < 0x20
          out << str.byteslice(chunk_start...i).to_s if i > chunk_start
          case b
          when 34 then out << '\"'
          when 92 then out << '\\\\'
          when 8  then out << '\b'
          when 9  then out << '\t'
          when 10 then out << '\n'
          when 12 then out << '\f'
          when 13 then out << '\r'
          else
            out << '\u00' << HEX_DIGITS[b >> 4] << HEX_DIGITS[b & 0x0F]
          end
          i += 1
          chunk_start = i
        else
          i += 1
        end
      end
      out << str.byteslice(chunk_start...len).to_s if len > chunk_start
      out << '"'
    end
  end

  def self.parse(source, symbolize_names: false)
    Parser.new(source, symbolize_names: symbolize_names).parse
  end

  def self.generate(value)
    Generator.generate(value, pretty: false)
  end

  def self.pretty_generate(value)
    Generator.generate(value, pretty: true)
  end
end

class String
  def to_json(*_args) = JSON.generate(self)
end

class Symbol
  def to_json(*_args) = JSON.generate(self)
end

class Integer
  def to_json(*_args) = JSON.generate(self)
end

class Float
  def to_json(*_args) = JSON.generate(self)
end

class TrueClass
  def to_json(*_args) = "true"
end

class FalseClass
  def to_json(*_args) = "false"
end

class NilClass
  def to_json(*_args) = "null"
end

class Array
  def to_json(*_args) = JSON.generate(self)
end

class Hash
  def to_json(*_args) = JSON.generate(self)
end
