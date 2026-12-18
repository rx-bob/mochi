# typed: ignore

# Pure-Ruby CGI.unescapeHTML shim targeting Spinel / gem-free CRuby execution.
class CGI
  NAMED_HTML_ENTITIES = {
    "amp" => "&",
    "lt" => "<",
    "gt" => ">",
    "quot" => "\"",
    "apos" => "'",
    "nbsp" => "\u00A0"
  }.freeze

  def self.unescapeHTML(string)
    return string unless string.include?("&")

    len = string.bytesize
    out = +""
    chunk_start = 0
    i = 0

    while i < len
      if string.getbyte(i) == 38 # '&'
        semi = find_entity_semicolon(string, i + 1, len)
        if semi
          entity = string.byteslice(i + 1, semi - i - 1)
          decoded = decode_html_entity(entity)
          if decoded
            out << string.byteslice(chunk_start, i - chunk_start) if i > chunk_start
            out << decoded
            i = semi + 1
            chunk_start = i
            next
          end
        end
      end
      i += 1
    end

    out << string.byteslice(chunk_start, len - chunk_start) if chunk_start < len
    out
  end

  def self.find_entity_semicolon(string, start_index, len)
    limit = start_index + 12
    limit = len if limit > len
    j = start_index
    while j < limit
      byte = string.getbyte(j)
      return j if byte == 59 # ';'
      # Stop early on '&', '<', or ASCII whitespace
      return nil if byte == 38 || byte == 60 || byte <= 32

      j += 1
    end
    nil
  end
  private_class_method :find_entity_semicolon

  def self.decode_html_entity(entity)
    return nil if entity.nil? || entity.empty?

    if entity.getbyte(0) == 35 # '#'
      return nil if entity.bytesize < 2

      second = entity.getbyte(1)
      if second == 120 || second == 88 # 'x' or 'X'
        hex = entity.byteslice(2, entity.bytesize - 2)
        return nil if hex.nil? || hex.empty? || !hex_digits?(hex)

        code = hex.to_i(16)
      else
        dec = entity.byteslice(1, entity.bytesize - 1)
        return nil if dec.nil? || dec.empty? || !decimal_digits?(dec)

        code = dec.to_i(10)
      end
      return nil if code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)

      return code.chr(Encoding::UTF_8)
    end

    NAMED_HTML_ENTITIES[entity]
  end
  private_class_method :decode_html_entity

  def self.decimal_digits?(str)
    i = 0
    len = str.bytesize
    while i < len
      b = str.getbyte(i)
      return false if b < 48 || b > 57

      i += 1
    end
    true
  end
  private_class_method :decimal_digits?

  def self.hex_digits?(str)
    i = 0
    len = str.bytesize
    while i < len
      b = str.getbyte(i)
      valid = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
      return false unless valid

      i += 1
    end
    true
  end
  private_class_method :hex_digits?
end
