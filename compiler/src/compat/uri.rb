# typed: ignore

# Pure-Ruby URI.parse shim targeting Spinel / gem-free CRuby execution.
module URI
  class Error < StandardError; end
  class InvalidURIError < Error; end

  class Generic
    attr_reader :path

    def initialize(path:)
      @path = path
    end
  end

  def self.parse(uri)
    unless uri.is_a?(String)
      raise InvalidURIError, "bad URI (is not URI?): #{uri.inspect}"
    end

    validate_uri_chars!(uri)

    # Strip fragment and query first
    without_fragment = strip_from_char(uri, "#")
    without_query = strip_from_char(without_fragment, "?")

    path = extract_path(without_query)
    Generic.new(path: path)
  end

  def self.validate_uri_chars!(uri)
    i = 0
    len = uri.bytesize
    while i < len
      b = uri.getbyte(i)
      # Reject control chars, whitespace (including space 32), DEL, non-ASCII, and < > " { } | \ ^ `
      if b <= 32 || b >= 127 || b == 34 || b == 60 || b == 62 || b == 92 || b == 94 || b == 96 || b == 123 || b == 124 || b == 125
        raise InvalidURIError, "bad URI (is not URI?): #{uri.inspect}"
      end
      i += 1
    end
  end
  private_class_method :validate_uri_chars!

  def self.strip_from_char(str, char)
    idx = str.index(char)
    idx ? str[0, idx] : str
  end
  private_class_method :strip_from_char

  def self.extract_path(str)
    if str.start_with?("//")
      rest = str[2..]
      slash = rest.index("/")
      return slash ? rest[slash..] : ""
    end

    colon = str.index(":")
    slash = str.index("/")
    if colon && (!slash || colon < slash)
      scheme = str[0, colon]
      if valid_scheme?(scheme)
        after_scheme = str[(colon + 1)..]
        if after_scheme.start_with?("//")
          authority_and_path = after_scheme[2..]
          path_slash = authority_and_path.index("/")
          return path_slash ? authority_and_path[path_slash..] : ""
        end
        return nil
      end
    end

    str
  end
  private_class_method :extract_path

  def self.valid_scheme?(scheme)
    return false if scheme.nil? || scheme.empty?

    first = scheme.getbyte(0)
    return false unless (first >= 65 && first <= 90) || (first >= 97 && first <= 122)

    i = 1
    len = scheme.bytesize
    while i < len
      b = scheme.getbyte(i)
      ok = (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 43 || b == 45 || b == 46
      return false unless ok

      i += 1
    end
    true
  end
  private_class_method :valid_scheme?
end
