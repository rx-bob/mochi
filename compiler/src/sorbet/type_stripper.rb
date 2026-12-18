# typed: strict

require "sorbet-runtime"

class SorbetTypeStripper
  extend T::Sig

  SIG_TOKEN = "sig"
  TYPE_ALIAS_TOKEN = "T.type_alias"
  PERCENT_TAGS = T.let(%w[q Q w W i I r s x].freeze, T::Array[String])
  INTERPOLATING_PERCENT_TAGS = T.let(%w[Q W I r x].freeze, T::Array[String])
  PAIRED_DELIMS = T.let({ "(" => ")", "[" => "]", "{" => "}", "<" => ">" }.freeze, T::Hash[String, String])
  REGEX_PRECEDING_KEYWORDS = T.let(
    %w[if unless while until elsif when and or not return yield break next case in then else do begin rescue ensure].freeze,
    T::Array[String]
  )

  class HeredocSpec
    extend T::Sig

    sig { returns(String) }
    attr_reader :ident

    sig { returns(T::Boolean) }
    attr_reader :indented

    sig { returns(T::Boolean) }
    attr_reader :interpolating

    sig { params(ident: String, indented: T::Boolean, interpolating: T::Boolean).void }
    def initialize(ident, indented, interpolating)
      @ident = ident
      @indented = indented
      @interpolating = interpolating
    end
  end

  class PercentHeader
    extend T::Sig

    sig { returns(T::Boolean) }
    attr_reader :interpolating

    sig { returns(T::Boolean) }
    attr_reader :regex

    sig { returns(String) }
    attr_reader :open_delim

    sig { returns(String) }
    attr_reader :close_delim

    sig { returns(Integer) }
    attr_reader :body_start

    sig { params(interpolating: T::Boolean, regex: T::Boolean, open_delim: String, close_delim: String, body_start: Integer).void }
    def initialize(interpolating, regex, open_delim, close_delim, body_start)
      @interpolating = interpolating
      @regex = regex
      @open_delim = open_delim
      @close_delim = close_delim
      @body_start = body_start
    end
  end

  sig { params(source: String).returns(String) }
  def self.strip(source)
    return source unless source.include?("T.") || source.include?("T::") || source.include?("sig") || source.include?("typed:") || source.include?("sorbet-runtime")

    code = remove_sorbet_directives(source)
    transform_calls(code)
  end

  sig { params(source: String).returns(String) }
  def self.remove_sorbet_directives(source)
    output = +""
    index = 0
    pending_heredocs = T.let([], T::Array[HeredocSpec])

    while index < source.length
      if source[index] == "\n"
        output << "\n"
        index += 1
        unless pending_heredocs.empty?
          pending_heredocs.each do |spec|
            heredoc_end = consume_heredoc_body(source, index, spec)
            output << source[index...heredoc_end].to_s
            index = heredoc_end
          end
          pending_heredocs.clear
        end
        next
      end

      if at_line_start_in_output?(output) && (magic_end = match_typed_magic_comment(source, index))
        rewind_horizontal_ws!(output)
        index = magic_end
        next
      end

      if at_statement_start_in_output?(output)
        if (stmt_end = match_sorbet_runtime_require(source, index)) || (stmt_end = match_sig_mixin(source, index))
          handled_end = apply_statement_removal!(source, index, stmt_end, output)
          index = handled_end
          next
        end
      end

      if token_at?(source, index, SIG_TOKEN) && prev_horizontal_non_ws_char(source, index) != "."
        open_index = skip_optional_paren_args(source, index + SIG_TOKEN.length, pending_heredocs)
        if open_index && source[open_index] == "{"
          close_index = find_matching(source, open_index, "{", "}", pending_heredocs)
          if close_index
            blank_end = trailing_semicolon_index(source, close_index + 1) || close_index
            output << blank_span(source[index..blank_end].to_s)
            index = blank_end + 1
            next
          end
        elsif open_index && token_at?(source, open_index, "do")
          close_index = find_matching_do_block(source, open_index, pending_heredocs)
          if close_index
            blank_end = trailing_semicolon_index(source, close_index)
            span_end = blank_end ? blank_end + 1 : close_index
            output << blank_span(source[index...span_end].to_s)
            index = span_end
            next
          end
        end
      end

      if token_at?(source, index, TYPE_ALIAS_TOKEN)
        assigned = prev_non_ws_char(source, index) == "="
        open_index = next_non_whitespace(source, index + TYPE_ALIAS_TOKEN.length)
        if open_index
          if source[open_index] == "{"
            close_index = find_matching(source, open_index, "{", "}", pending_heredocs)
            if close_index
              if assigned
                output << preserve_newlines(source[index..close_index].to_s, "nil")
                index = close_index + 1
              else
                blank_end = trailing_semicolon_index(source, close_index + 1) || close_index
                output << blank_span(source[index..blank_end].to_s)
                index = blank_end + 1
              end
              next
            end
          elsif token_at?(source, open_index, "do")
            close_index = find_matching_do_block(source, open_index, pending_heredocs)
            if close_index
              if assigned
                output << preserve_newlines(source[index...close_index].to_s, "nil")
                index = close_index
              else
                blank_end = trailing_semicolon_index(source, close_index)
                span_end = blank_end ? blank_end + 1 : close_index
                output << blank_span(source[index...span_end].to_s)
                index = span_end
              end
              next
            end
          elsif source[open_index] == "("
            close_index = find_matching(source, open_index, "(", ")", pending_heredocs)
            if close_index
              if assigned
                output << preserve_newlines(source[index..close_index].to_s, "nil")
                index = close_index + 1
              else
                blank_end = trailing_semicolon_index(source, close_index + 1) || close_index
                output << blank_span(source[index..blank_end].to_s)
                index = blank_end + 1
              end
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

      if ending = skip_literal_or_comment(source, index, pending_heredocs)
        output << source[index...ending].to_s
        index = ending
        next
      end

      output << T.must(source[index])
      index += 1
    end

    output
  end
  private_class_method :remove_sorbet_directives

  sig { params(source: String).returns(String) }
  def self.transform_calls(source)
    output = +""
    index = 0
    pending_heredocs = T.let([], T::Array[HeredocSpec])

    while index < source.length
      if source[index] == "\n"
        output << "\n"
        index += 1
        unless pending_heredocs.empty?
          pending_heredocs.each do |spec|
            heredoc_end = consume_heredoc_body(source, index, spec)
            body = source[index...heredoc_end].to_s
            output << (spec.interpolating ? transform_interpolated_heredoc_body(body) : body)
            index = heredoc_end
          end
          pending_heredocs.clear
        end
        next
      end

      if transformed = transform_interpolating_literal(source, index)
        output << transformed[0]
        index = transformed[1]
        next
      end

      if ending = skip_literal_or_comment(source, index, pending_heredocs)
        output << source[index...ending].to_s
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
                    elsif token_at?(source, index, "T.bind")
                      transform_first_argument(source, index, "T.bind")
                    elsif token_at?(source, index, "T::Array")
                      transform_type_constant(source, index, "T::Array", "Array")
                    elsif token_at?(source, index, "T::Hash")
                      transform_type_constant(source, index, "T::Hash", "Hash")
                    elsif token_at?(source, index, "T::Set")
                      transform_type_constant(source, index, "T::Set", "Set")
                    elsif token_at?(source, index, "T::Boolean")
                      ["TrueClass", index + "T::Boolean".length]
                    elsif token_at?(source, index, "T.nilable")
                      transform_type_call(source, index, "T.nilable", "Object")
                    elsif token_at?(source, index, "T.any")
                      transform_type_call(source, index, "T.any", "Object")
                    elsif token_at?(source, index, "T.class_of")
                      transform_type_call(source, index, "T.class_of", "Class")
                    elsif token_at?(source, index, "T.untyped")
                      ["Object", index + "T.untyped".length]
                    elsif token_at?(source, index, "T.noreturn")
                      ["Object", index + "T.noreturn".length]
                    end
      if transformed
        output << transformed[0]
        collect_pending_heredocs(transformed[0], pending_heredocs)
        index = transformed[1]
      else
        output << T.must(source[index])
        index += 1
      end
    end

    output
  end
  private_class_method :transform_calls

  sig { params(source: String, index: Integer).returns(T.nilable([String, Integer])) }
  def self.transform_interpolating_literal(source, index)
    char = source[index]
    if char == "\"" || char == "`"
      return transform_delimited_interpolating(source, index + 1, char, char, false, false, +char.dup)
    elsif char == "%" && (pct = parse_percent_literal_header(source, index)) && pct.interpolating
      header = source[index...pct.body_start].to_s
      return transform_delimited_interpolating(
        source,
        pct.body_start,
        pct.open_delim,
        pct.close_delim,
        pct.open_delim != pct.close_delim,
        pct.regex,
        +header
      )
    elsif char == "/" && regex_start?(source, index)
      return transform_regex_interpolating(source, index)
    end

    nil
  end
  private_class_method :transform_interpolating_literal

  sig do
    params(
      source: String,
      cursor: Integer,
      open_delim: String,
      close_delim: String,
      paired: T::Boolean,
      is_regex: T::Boolean,
      output: String
    ).returns([String, Integer])
  end
  def self.transform_delimited_interpolating(source, cursor, open_delim, close_delim, paired, is_regex, output)
    depth = 1
    while cursor < source.length
      current = T.must(source[cursor])
      if current == "\\"
        if cursor + 1 < source.length
          output << source[cursor, 2].to_s
          cursor += 2
        else
          output << current
          cursor += 1
        end
      elsif current == "#" && source[cursor + 1] == "{"
        close_brace = find_matching(source, cursor + 1, "{", "}")
        if close_brace
          inner = source[(cursor + 2)...close_brace].to_s
          output << "\#{" << transform_calls(inner) << "}"
          cursor = close_brace + 1
        else
          output << current
          cursor += 1
        end
      elsif paired && current == open_delim
        depth += 1
        output << current
        cursor += 1
      elsif current == close_delim
        depth -= 1
        output << current
        cursor += 1
        if depth.zero?
          if is_regex
            while cursor < source.length && /[a-zA-Z]/.match?(T.must(source[cursor]))
              output << T.must(source[cursor])
              cursor += 1
            end
          end
          return [output, cursor]
        end
      else
        output << current
        cursor += 1
      end
    end
    [output, source.length]
  end
  private_class_method :transform_delimited_interpolating

  sig { params(source: String, index: Integer).returns([String, Integer]) }
  def self.transform_regex_interpolating(source, index)
    output = +"/"
    cursor = index + 1
    in_char_class = T.let(false, T::Boolean)

    while cursor < source.length
      current = T.must(source[cursor])
      if current == "\\"
        if cursor + 1 < source.length
          output << source[cursor, 2].to_s
          cursor += 2
        else
          output << current
          cursor += 1
        end
      elsif !in_char_class && current == "["
        in_char_class = true
        output << current
        cursor += 1
      elsif in_char_class && current == "]"
        in_char_class = false
        output << current
        cursor += 1
      elsif current == "#" && source[cursor + 1] == "{"
        close_brace = find_matching(source, cursor + 1, "{", "}")
        if close_brace
          inner = source[(cursor + 2)...close_brace].to_s
          output << "\#{" << transform_calls(inner) << "}"
          cursor = close_brace + 1
        else
          output << current
          cursor += 1
        end
      elsif !in_char_class && current == "/"
        output << "/"
        cursor += 1
        while cursor < source.length && /[a-zA-Z]/.match?(T.must(source[cursor]))
          output << T.must(source[cursor])
          cursor += 1
        end
        return [output, cursor]
      else
        output << current
        cursor += 1
      end
    end

    [output, source.length]
  end
  private_class_method :transform_regex_interpolating

  sig { params(body: String).returns(String) }
  def self.transform_interpolated_heredoc_body(body)
    return body unless body.include?("\#{") && (body.include?("T.") || body.include?("T::"))

    output = +""
    cursor = 0
    while cursor < body.length
      current = T.must(body[cursor])
      if current == "\\"
        if cursor + 1 < body.length
          output << body[cursor, 2].to_s
          cursor += 2
        else
          output << current
          cursor += 1
        end
      elsif current == "#" && body[cursor + 1] == "{"
        close_brace = find_matching(body, cursor + 1, "{", "}")
        if close_brace
          inner = body[(cursor + 2)...close_brace].to_s
          output << "\#{" << transform_calls(inner) << "}"
          cursor = close_brace + 1
        else
          output << current
          cursor += 1
        end
      else
        output << current
        cursor += 1
      end
    end
    output
  end
  private_class_method :transform_interpolated_heredoc_body

  sig { params(source: String, index: Integer, token: String).returns(T.nilable([String, Integer])) }
  def self.transform_first_argument(source, index, token)
    open_index = next_non_whitespace(source, index + token.length)
    return nil unless open_index && source[open_index] == "("

    close_index = find_matching(source, open_index, "(", ")")
    return nil unless close_index

    inner = source[(open_index + 1)...close_index].to_s
    extracted = extract_first_argument_with_heredocs(inner)
    replacement = transform_calls(extracted.strip)
    [preserve_newlines(source[index..close_index].to_s, replacement), close_index + 1]
  end
  private_class_method :transform_first_argument

  sig { params(inner: String).returns(String) }
  def self.extract_first_argument_with_heredocs(inner)
    pending_heredocs = T.let([], T::Array[HeredocSpec])
    depth = 0
    index = 0

    while index < inner.length
      if inner[index] == "\n"
        index += 1
        unless pending_heredocs.empty?
          pending_heredocs.each { |spec| index = consume_heredoc_body(inner, index, spec) }
          pending_heredocs.clear
        end
        next
      end

      if ending = skip_literal_or_comment(inner, index, pending_heredocs)
        index = ending
        next
      end

      case inner[index]
      when "(", "[", "{" then depth += 1
      when ")", "]", "}" then depth -= 1 if depth.positive?
      when ","
        if depth.zero?
          prefix = inner[0...index].to_s
          if !pending_heredocs.empty? && (nl = inner.index("\n", index))
            cursor = nl + 1
            pending_heredocs.each { |spec| cursor = consume_heredoc_body(inner, cursor, spec) }
            return prefix + "\n" + inner[(nl + 1)...cursor].to_s
          end
          return prefix
        end
      end
      index += 1
    end
    inner
  end
  private_class_method :extract_first_argument_with_heredocs

  sig { params(source: String, index: Integer, token: String, replacement: String).returns([String, Integer]) }
  def self.transform_type_constant(source, index, token, replacement)
    open_index = next_non_whitespace(source, index + token.length)
    if open_index && source[open_index] == "["
      close_index = find_matching(source, open_index, "[", "]")
      return [preserve_newlines(source[index..close_index].to_s, replacement), close_index + 1] if close_index
    end
    [replacement, index + token.length]
  end
  private_class_method :transform_type_constant

  sig { params(source: String, index: Integer, token: String, replacement: String).returns([String, Integer]) }
  def self.transform_type_call(source, index, token, replacement)
    open_index = next_non_whitespace(source, index + token.length)
    if open_index && source[open_index] == "("
      close_index = find_matching(source, open_index, "(", ")")
      return [preserve_newlines(source[index..close_index].to_s, replacement), close_index + 1] if close_index
    end
    [replacement, index + token.length]
  end
  private_class_method :transform_type_call

  sig do
    params(
      source: String,
      open_index: Integer,
      open_char: String,
      close_char: String,
      outer_heredocs: T.nilable(T::Array[HeredocSpec])
    ).returns(T.nilable(Integer))
  end
  def self.find_matching(source, open_index, open_char, close_char, outer_heredocs = nil)
    depth = 0
    index = open_index
    local_heredocs = T.let([], T::Array[HeredocSpec])

    while index < source.length
      if source[index] == "\n"
        index += 1
        unless local_heredocs.empty?
          local_heredocs.each { |spec| index = consume_heredoc_body(source, index, spec) }
          local_heredocs.clear
        end
        if outer_heredocs && !outer_heredocs.empty?
          outer_heredocs.each { |spec| index = consume_heredoc_body(source, index, spec) }
          outer_heredocs.clear
        end
        next
      end

      if ending = skip_literal_or_comment(source, index, local_heredocs)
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

  sig { params(source: String, do_index: Integer, outer_heredocs: T.nilable(T::Array[HeredocSpec])).returns(T.nilable(Integer)) }
  def self.find_matching_do_block(source, do_index, outer_heredocs = nil)
    depth = 1
    index = do_index + 2
    local_heredocs = T.let([], T::Array[HeredocSpec])

    while index < source.length
      if source[index] == "\n"
        index += 1
        unless local_heredocs.empty?
          local_heredocs.each { |spec| index = consume_heredoc_body(source, index, spec) }
          local_heredocs.clear
        end
        if outer_heredocs && !outer_heredocs.empty?
          outer_heredocs.each { |spec| index = consume_heredoc_body(source, index, spec) }
          outer_heredocs.clear
        end
        next
      end

      if ending = skip_literal_or_comment(source, index, local_heredocs)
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

  sig { params(source: String, index: Integer, pending_heredocs: T::Array[HeredocSpec]).returns(T.nilable(Integer)) }
  def self.skip_literal_or_comment(source, index, pending_heredocs)
    char = source[index]
    if char == "'"
      cursor = index + 1
      while cursor < source.length
        current = T.must(source[cursor])
        if current == "\\"
          cursor += 2
        elsif current == "'"
          return cursor + 1
        else
          cursor += 1
        end
      end
      source.length
    elsif char == "\"" || char == "`"
      skip_delimited_literal(source, index + 1, char, char, false, true, false)
    elsif char == "#"
      source.index("\n", index) || source.length
    elsif char == "=" && (index.zero? || source[index - 1] == "\n") && source[index, 6] == "=begin" && (index + 6 == source.length || whitespace?(T.must(source[index + 6])))
      skip_block_comment(source, index + 6)
    elsif char == "<" && (heredoc_end = parse_heredoc_opener(source, index, pending_heredocs))
      heredoc_end
    elsif char == "%" && (pct = parse_percent_literal_header(source, index))
      skip_delimited_literal(
        source,
        pct.body_start,
        pct.open_delim,
        pct.close_delim,
        pct.open_delim != pct.close_delim,
        pct.interpolating,
        pct.regex
      )
    elsif char == "/" && regex_start?(source, index)
      skip_regex_literal(source, index)
    end
  end
  private_class_method :skip_literal_or_comment

  sig do
    params(
      source: String,
      cursor: Integer,
      open_delim: String,
      close_delim: String,
      paired: T::Boolean,
      interpolating: T::Boolean,
      is_regex: T::Boolean
    ).returns(Integer)
  end
  def self.skip_delimited_literal(source, cursor, open_delim, close_delim, paired, interpolating, is_regex)
    depth = 1
    while cursor < source.length
      current = T.must(source[cursor])
      if current == "\\"
        cursor += 2
      elsif interpolating && current == "#" && source[cursor + 1] == "{"
        close_brace = find_matching(source, cursor + 1, "{", "}")
        cursor = close_brace ? close_brace + 1 : cursor + 2
      elsif paired && current == open_delim
        depth += 1
        cursor += 1
      elsif current == close_delim
        depth -= 1
        cursor += 1
        if depth.zero?
          cursor += 1 while is_regex && cursor < source.length && /[a-zA-Z]/.match?(T.must(source[cursor]))
          return cursor
        end
      else
        cursor += 1
      end
    end
    source.length
  end
  private_class_method :skip_delimited_literal

  sig { params(source: String, index: Integer).returns(Integer) }
  def self.skip_regex_literal(source, index)
    cursor = index + 1
    in_char_class = T.let(false, T::Boolean)
    while cursor < source.length
      current = T.must(source[cursor])
      if current == "\\"
        cursor += 2
      elsif !in_char_class && current == "["
        in_char_class = true
        cursor += 1
      elsif in_char_class && current == "]"
        in_char_class = false
        cursor += 1
      elsif current == "#" && source[cursor + 1] == "{"
        close_brace = find_matching(source, cursor + 1, "{", "}")
        cursor = close_brace ? close_brace + 1 : cursor + 2
      elsif !in_char_class && current == "/"
        cursor += 1
        cursor += 1 while cursor < source.length && /[a-zA-Z]/.match?(T.must(source[cursor]))
        return cursor
      else
        cursor += 1
      end
    end
    source.length
  end
  private_class_method :skip_regex_literal

  sig { params(source: String, cursor: Integer).returns(Integer) }
  def self.skip_block_comment(source, cursor)
    while cursor < source.length
      nl = source.index("\n", cursor)
      line_start = nl ? nl + 1 : source.length
      break if line_start >= source.length

      if source[line_start, 4] == "=end" && (line_start + 4 == source.length || whitespace?(T.must(source[line_start + 4])))
        return source.index("\n", line_start) || source.length
      end
      cursor = line_start
    end
    source.length
  end
  private_class_method :skip_block_comment

  sig { params(source: String, index: Integer, pending_heredocs: T::Array[HeredocSpec]).returns(T.nilable(Integer)) }
  def self.parse_heredoc_opener(source, index, pending_heredocs)
    return nil unless source[index, 2] == "<<"

    if index.positive?
      before = T.must(source[index - 1])
      return nil if word_char?(before) || before == ")" || before == "]" || before == "\"" || before == "'"
    end

    cursor = index + 2
    indented = false
    if cursor < source.length && (source[cursor] == "-" || source[cursor] == "~")
      indented = true
      cursor += 1
    end
    return nil if cursor >= source.length

    quote = T.must(source[cursor])
    if quote == "'" || quote == "\"" || quote == "`"
      interpolating = (quote != "'")
      ident_start = cursor + 1
      ident_end = ident_start
      ident_end += 1 while ident_end < source.length && source[ident_end] != quote && source[ident_end] != "\n"
      return nil unless ident_end < source.length && source[ident_end] == quote

      ident = source[ident_start...ident_end].to_s
      pending_heredocs << HeredocSpec.new(ident, indented, interpolating)
      ident_end + 1
    elsif ident_start_char?(quote)
      ident_end = cursor + 1
      ident_end += 1 while ident_end < source.length && word_char?(T.must(source[ident_end]))
      ident = source[cursor...ident_end].to_s
      pending_heredocs << HeredocSpec.new(ident, indented, true)
      ident_end
    end
  end
  private_class_method :parse_heredoc_opener

  sig { params(source: String, start_index: Integer, spec: HeredocSpec).returns(Integer) }
  def self.consume_heredoc_body(source, start_index, spec)
    cursor = start_index
    while cursor < source.length
      line_end = source.index("\n", cursor)
      line_end_excl = line_end || source.length
      line_content = source[cursor...line_end_excl].to_s.delete_suffix("\r")
      candidate = spec.indented ? line_content.lstrip : line_content
      return line_end ? line_end + 1 : source.length if candidate == spec.ident

      if spec.interpolating
        pos = cursor
        while pos < line_end_excl
          ch = source[pos]
          if ch == "\\"
            pos += 2
          elsif ch == "#" && source[pos + 1] == "{"
            brace_close = find_matching(source, pos + 1, "{", "}")
            if brace_close && brace_close >= line_end_excl
              pos = brace_close + 1
              line_end = source.index("\n", pos)
              line_end_excl = line_end || source.length
              next
            end
            pos = brace_close ? brace_close + 1 : pos + 2
          else
            pos += 1
          end
        end
      end

      cursor = line_end ? line_end + 1 : source.length
    end
    source.length
  end
  private_class_method :consume_heredoc_body

  sig { params(source: String, index: Integer).returns(T.nilable(PercentHeader)) }
  def self.parse_percent_literal_header(source, index)
    return nil unless source[index] == "%"

    if index.positive?
      prev = T.must(source[index - 1])
      return nil if word_char?(prev) || prev == ")" || prev == "]"
    end

    next_char = source[index + 1]
    return nil unless next_char

    if PERCENT_TAGS.include?(next_char)
      delim = source[index + 2]
      return nil unless delim && !word_char?(delim) && !whitespace?(delim)

      interpolating = INTERPOLATING_PERCENT_TAGS.include?(next_char)
      close_delim = PAIRED_DELIMS.fetch(delim, delim)
      PercentHeader.new(interpolating, next_char == "r", delim, close_delim, index + 3)
    elsif !word_char?(next_char) && !whitespace?(next_char) && next_char != "="
      close_delim = PAIRED_DELIMS.fetch(next_char, next_char)
      PercentHeader.new(true, false, next_char, close_delim, index + 2)
    end
  end
  private_class_method :parse_percent_literal_header

  sig { params(source: String, index: Integer).returns(T::Boolean) }
  def self.regex_start?(source, index)
    return false unless source[index] == "/"

    after = source[index + 1]
    return false if after == "="

    cursor = index - 1
    saw_space = T.let(false, T::Boolean)
    while cursor >= 0 && horizontal_ws?(T.must(source[cursor]))
      saw_space = true
      cursor -= 1
    end
    return true if cursor < 0

    prev = T.must(source[cursor])
    return true if "\n\r(,[{;=~!&|?:+-*/%<>^".include?(prev)

    if word_char?(prev)
      word_start = cursor
      word_start -= 1 while word_start.positive? && word_char?(T.must(source[word_start - 1]))
      word = source[word_start..cursor].to_s
      return true if REGEX_PRECEDING_KEYWORDS.include?(word)
      return true if saw_space && after && !whitespace?(after)
    end

    false
  end
  private_class_method :regex_start?

  sig { params(output: String).returns(T::Boolean) }
  def self.at_line_start_in_output?(output)
    last_nl = output.rindex("\n")
    tail = last_nl ? output[(last_nl + 1)..].to_s : output
    tail.delete(" \t").empty?
  end
  private_class_method :at_line_start_in_output?

  sig { params(output: String).returns(T::Boolean) }
  def self.at_statement_start_in_output?(output)
    last_nl = output.rindex("\n")
    last_semi = output.rindex(";")
    boundary = if last_nl && last_semi
                 last_nl > last_semi ? last_nl : last_semi
               else
                 last_nl || last_semi
               end
    tail = boundary ? output[(boundary + 1)..].to_s : output
    tail.delete(" \t").empty?
  end
  private_class_method :at_statement_start_in_output?

  sig { params(output: String).void }
  def self.rewind_horizontal_ws!(output)
    output.slice!(-1) while !output.empty? && horizontal_ws?(T.must(output[-1]))
  end
  private_class_method :rewind_horizontal_ws!

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.match_typed_magic_comment(source, index)
    return nil unless source[index] == "#"

    line_end = source.index("\n", index) || source.length
    segment = source[index...line_end].to_s
    return line_end if /\A#[ \t]*typed:[ \t]*\w+/.match?(segment)

    nil
  end
  private_class_method :match_typed_magic_comment

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.match_sorbet_runtime_require(source, index)
    return nil unless token_at?(source, index, "require")

    cursor = skip_horizontal_ws(source, index + 7)
    has_paren = false
    if cursor < source.length && source[cursor] == "("
      has_paren = true
      cursor = skip_horizontal_ws(source, cursor + 1)
    elsif cursor == index + 7
      return nil
    end

    if source[cursor, 16] == "\"sorbet-runtime\"" || source[cursor, 16] == "'sorbet-runtime'"
      cursor += 16
    else
      return nil
    end

    if has_paren
      cursor = skip_horizontal_ws(source, cursor)
      return nil unless cursor < source.length && source[cursor] == ")"
      cursor += 1
    end

    cursor
  end
  private_class_method :match_sorbet_runtime_require

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.match_sig_mixin(source, index)
    keyword = if token_at?(source, index, "extend")
                "extend"
              elsif token_at?(source, index, "include")
                "include"
              end
    return nil unless keyword

    cursor = skip_horizontal_ws(source, index + keyword.length)
    return nil if cursor == index + keyword.length
    return nil unless token_at?(source, cursor, "T::Sig")

    cursor + "T::Sig".length
  end
  private_class_method :match_sig_mixin

  sig { params(source: String, index: Integer, stmt_end: Integer, output: String).returns(Integer) }
  def self.apply_statement_removal!(source, index, stmt_end, output)
    after = skip_horizontal_ws(source, stmt_end)
    if after >= source.length || source[after] == "\n" || source[after] == "\r" || source[after] == "#"
      rewind_horizontal_ws!(output) if at_line_start_in_output?(output)
      return source.index("\n", after) || source.length
    elsif source[after] == ";"
      rest = skip_horizontal_ws(source, after + 1)
      if rest >= source.length || source[rest] == "\n" || source[rest] == "\r" || source[rest] == "#"
        rewind_horizontal_ws!(output) if at_line_start_in_output?(output)
        return source.index("\n", rest) || source.length
      end
      output << blank_span(source[index..after].to_s)
      return after + 1
    end

    output << "nil"
    stmt_end
  end
  private_class_method :apply_statement_removal!

  sig { params(source: String, index: Integer, pending_heredocs: T::Array[HeredocSpec]).returns(T.nilable(Integer)) }
  def self.skip_optional_paren_args(source, index, pending_heredocs)
    open_index = next_non_whitespace(source, index)
    return nil unless open_index

    if source[open_index] == "("
      close_paren = find_matching(source, open_index, "(", ")", pending_heredocs)
      return nil unless close_paren

      return next_non_whitespace(source, close_paren + 1)
    end
    open_index
  end
  private_class_method :skip_optional_paren_args

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.trailing_semicolon_index(source, index)
    cursor = skip_horizontal_ws(source, index)
    cursor < source.length && source[cursor] == ";" ? cursor : nil
  end
  private_class_method :trailing_semicolon_index

  sig { params(source: String, index: Integer).returns(T.nilable(String)) }
  def self.prev_non_ws_char(source, index)
    cursor = index - 1
    cursor -= 1 while cursor >= 0 && whitespace?(T.must(source[cursor]))
    cursor >= 0 ? source[cursor] : nil
  end
  private_class_method :prev_non_ws_char

  sig { params(source: String, index: Integer).returns(T.nilable(String)) }
  def self.prev_horizontal_non_ws_char(source, index)
    cursor = index - 1
    cursor -= 1 while cursor >= 0 && horizontal_ws?(T.must(source[cursor]))
    cursor >= 0 ? source[cursor] : nil
  end
  private_class_method :prev_horizontal_non_ws_char

  sig { params(snippet: String, pending_heredocs: T::Array[HeredocSpec]).void }
  def self.collect_pending_heredocs(snippet, pending_heredocs)
    return unless snippet.include?("<<")

    index = 0
    while index < snippet.length
      if snippet[index] == "\n"
        index += 1
        unless pending_heredocs.empty?
          pending_heredocs.each { |spec| index = consume_heredoc_body(snippet, index, spec) }
          pending_heredocs.clear
        end
        next
      end
      if ending = skip_literal_or_comment(snippet, index, pending_heredocs)
        index = ending
        next
      end
      index += 1
    end
  end
  private_class_method :collect_pending_heredocs

  sig { params(source: String, index: Integer, token: String).returns(T::Boolean) }
  def self.token_at?(source, index, token)
    return false unless source[index, token.length] == token

    before = index.zero? ? "\0" : T.must(source[index - 1])
    after_index = index + token.length
    after = after_index < source.length ? T.must(source[after_index]) : "\0"
    return false if word_char?(before) || word_char?(after)
    return false if before == ":"
    return false if before == "." && (index < 2 || source[index - 2] != ".")
    return false if token == SIG_TOKEN && before == "@"

    true
  end
  private_class_method :token_at?

  sig { params(char: String).returns(T::Boolean) }
  def self.word_char?(char)
    /[A-Za-z0-9_]/.match?(char) || (!char.empty? && char.getbyte(0).to_i >= 128)
  end
  private_class_method :word_char?

  sig { params(char: String).returns(T::Boolean) }
  def self.ident_start_char?(char)
    /[A-Za-z_]/.match?(char) || (!char.empty? && char.getbyte(0).to_i >= 128)
  end
  private_class_method :ident_start_char?

  sig { params(char: String).returns(T::Boolean) }
  def self.horizontal_ws?(char) = char == " " || char == "\t"
  private_class_method :horizontal_ws?

  sig { params(char: String).returns(T::Boolean) }
  def self.whitespace?(char) = /\s/.match?(char)
  private_class_method :whitespace?

  sig { params(source: String, index: Integer).returns(Integer) }
  def self.skip_horizontal_ws(source, index)
    cursor = index
    cursor += 1 while cursor < source.length && horizontal_ws?(T.must(source[cursor]))
    cursor
  end
  private_class_method :skip_horizontal_ws

  sig { params(source: String, index: Integer).returns(T.nilable(Integer)) }
  def self.next_non_whitespace(source, index)
    cursor = index
    cursor += 1 while cursor < source.length && whitespace?(T.must(source[cursor]))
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
