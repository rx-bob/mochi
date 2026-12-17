# typed: strict

require "sorbet-runtime"

class SorbetTypeStripper
  extend T::Sig
  SIG_TOKEN = "sig"
  TYPE_ALIAS_TOKEN = "T.type_alias"

  sig { params(source: String).returns(String) }
  def self.strip(source)
    return source unless source.include?("T.") || source.include?("T::") || source.include?("sig") || source.include?("typed:")
    code = remove_magic_comments_and_sig_extends(source)
    code = remove_braced_statements(code, SIG_TOKEN)
    code = remove_braced_statements(code, TYPE_ALIAS_TOKEN)
    code = remove_type_alias_assignments(code)
    transform_calls(code)
  end

  sig { params(source: String).returns(String) }
  def self.remove_magic_comments_and_sig_extends(source)
    source.lines(chomp: false).map do |line|
      stripped = line.strip
      if /\A#\s*typed:\s*\w+/.match?(stripped) || stripped == "extend T::Sig" || stripped.start_with?("extend T::Sig #") || stripped == "include T::Sig" || stripped.start_with?("include T::Sig #")
        "\n" * line.count("\n")
      else
        line
      end
    end.join
  end
  private_class_method :remove_magic_comments_and_sig_extends

  sig { params(source: String, token: String).returns(String) }
  def self.remove_braced_statements(source, token)
    output = +""
    index = 0
    while index < source.length
      if ending = skip_literal_or_comment(source, index)
        output << source[index...ending]
        index = ending
        next
      end
      if token_at?(source, index, token)
        open_index = next_non_whitespace(source, index + token.length)
        if open_index && source[open_index] == "{"
          close_index = find_matching(source, open_index, "{", "}")
          if close_index
            output << blank_span(source[index..close_index].to_s)
            index = close_index + 1
            next
          end
        elsif (token == SIG_TOKEN || token == TYPE_ALIAS_TOKEN) && open_index && token_at?(source, open_index, "do")
          close_index = find_matching_do_block(source, open_index)
          if close_index
            output << blank_span(source[index...close_index].to_s)
            index = close_index
            next
          end
        end
      end
      output << source[index]
      index += 1
    end
    output
  end
  private_class_method :remove_braced_statements

  sig { params(source: String).returns(String) }
  def self.remove_type_alias_assignments(source)
    output = +""
    index = 0
    while index < source.length
      if ending = skip_literal_or_comment(source, index)
        output << source[index...ending]
        index = ending
        next
      end
      if token_at?(source, index, TYPE_ALIAS_TOKEN)
        open_index = next_non_whitespace(source, index + TYPE_ALIAS_TOKEN.length)
        if open_index
          if source[open_index] == "("
            close_index = find_matching(source, open_index, "(", ")")
            if close_index
              output << blank_span(source[index..close_index].to_s)
              index = close_index + 1
              next
            end
          elsif source[open_index] == "="
            line_end = source.index("\n", open_index) || source.length
            output << blank_span(source[index...line_end].to_s)
            index = line_end
            next
          end
        end
      end
      output << source[index]
      index += 1
    end
    output
  end
  private_class_method :remove_type_alias_assignments

  sig { params(source: String).returns(String) }
  def self.transform_calls(source)
    output = +""
    index = 0
    while index < source.length
      if ending = skip_literal_or_comment(source, index)
        output << source[index...ending]
        index = ending
        next
      end
      transformed = if token_at?(source, index, "T.let")
                      transform_first_argument(source, index, "T.let")
                    elsif token_at?(source, index, "T.must")
                      transform_first_argument(source, index, "T.must")
                    elsif token_at?(source, index, "T.cast")
                      transform_first_argument(source, index, "T.cast")
                    elsif token_at?(source, index, "T.unsafe")
                      transform_first_argument(source, index, "T.unsafe")
                    elsif token_at?(source, index, "T.reveal_type")
                      transform_first_argument(source, index, "T.reveal_type")
                    elsif token_at?(source, index, "T.absurd")
                      transform_first_argument(source, index, "T.absurd")
                    elsif token_at?(source, index, "T::Array")
                      transform_type_constant(source, index, "T::Array", "Array")
                    elsif token_at?(source, index, "T::Hash")
                      transform_type_constant(source, index, "T::Hash", "Hash")
                    elsif token_at?(source, index, "T::Boolean")
                      ["TrueClass", index + "T::Boolean".length]
                    end
      if transformed
        output << transformed[0]
        index = transformed[1]
      else
        output << source[index]
        index += 1
      end
    end
    output
  end
  private_class_method :transform_calls

  sig { params(source: String, index: Integer, token: String).returns(T.nilable([String, Integer])) }
  def self.transform_first_argument(source, index, token)
    open_index = next_non_whitespace(source, index + token.length)
    return nil unless open_index && source[open_index] == "("
    close_index = find_matching(source, open_index, "(", ")")
    return nil unless close_index
    inner = source[(open_index + 1)...close_index].to_s
    replacement = transform_calls(first_argument(inner).strip)
    [preserve_newlines(source[index..close_index].to_s, replacement), close_index + 1]
  end
  private_class_method :transform_first_argument

  sig { params(source: String, index: Integer, token: String, replacement: String).returns(T.nilable([String, Integer])) }
  def self.transform_type_constant(source, index, token, replacement)
    open_index = next_non_whitespace(source, index + token.length)
    return nil unless open_index && source[open_index] == "["
    close_index = find_matching(source, open_index, "[", "]")
    return nil unless close_index
    [preserve_newlines(source[index..close_index].to_s, replacement), close_index + 1]
  end
  private_class_method :transform_type_constant

  sig { params(inner: String).returns(String) }
  def self.first_argument(inner)
    depth = 0
    index = 0
    while index < inner.length
      if ending = skip_literal_or_comment(inner, index)
        index = ending
        next
      end
      case inner[index]
      when "(", "[", "{" then depth += 1
      when ")", "]", "}" then depth -= 1 if depth.positive?
      when "," then return T.must(inner[0...index]) if depth.zero?
      end
      index += 1
    end
    inner
  end
  private_class_method :first_argument

  sig { params(source: String, open_index: Integer, open_char: String, close_char: String).returns(T.nilable(Integer)) }
  def self.find_matching(source, open_index, open_char, close_char)
    depth = 0
    index = open_index
    while index < source.length
      if ending = skip_literal_or_comment(source, index)
        index = ending
        next
      end
      depth += 1 if source[index] == open_char
      if source[index] == close_char
        depth -= 1
        return index if depth.zero?
      end
      index += 1
    end
    nil
  end
  private_class_method :find_matching

  sig { params(source: String, do_index: Integer).returns(T.nilable(Integer)) }
  def self.find_matching_do_block(source, do_index)
    depth = 1
    index = do_index + 2
    while index < source.length
      if ending = skip_literal_or_comment(source, index)
        index = ending
        next
      end
      if token_at?(source, index, "do")
        depth += 1
        index += 2
      elsif token_at?(source, index, "end")
        depth -= 1
        return index + 3 if depth.zero?
        index += 3
      else
        index += 1
      end
    end
    nil
  end
  private_class_method :find_matching_do_block

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.skip_literal_or_comment(source, index)
    char = source[index]
    if %w[" ' `].include?(char)
      cursor = index + 1
      while cursor < source.length
        current = source[cursor]
        if current == "\\"
          cursor += 2
        elsif current == char
          return cursor + 1
        else
          cursor += 1
        end
      end
      source.length
    elsif char == "#"
      source.index("\n", index) || source.length
    end
  end
  private_class_method :skip_literal_or_comment

  sig { params(source: String, index: Integer, token: String).returns(T::Boolean) }
  def self.token_at?(source, index, token)
    return false unless source[index, token.length] == token
    before = index.zero? ? "\0" : T.must(source[index - 1])
    after_index = index + token.length
    after = after_index < source.length ? T.must(source[after_index]) : "\0"
    !word_char?(before) && !word_char?(after)
  end
  private_class_method :token_at?

  sig { params(char: String).returns(T::Boolean) }
  def self.word_char?(char) = /[\p{L}\p{N}_]/.match?(char)
  private_class_method :word_char?

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.next_non_whitespace(source, index)
    cursor = index
    cursor += 1 while cursor < source.length && T.must(source[cursor]).match?(/\s/)
    cursor < source.length ? cursor : nil
  end
  private_class_method :next_non_whitespace

  sig { params(span: String).returns(String) }
  def self.blank_span(span) = span.gsub(/[^\n]/, " ")
  private_class_method :blank_span

  sig { params(original: String, replacement: String).returns(String) }
  def self.preserve_newlines(original, replacement)
    missing = original.count("\n") - replacement.count("\n")
    missing.positive? ? replacement + ("\n" * missing) : replacement
  end
  private_class_method :preserve_newlines
end

class Sorbet
  TypeStripper = SorbetTypeStripper unless const_defined?(:TypeStripper, false)
end
