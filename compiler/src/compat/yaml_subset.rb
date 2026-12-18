# typed: strict

require "sorbet-runtime"

module YamlSubset
  class Error < StandardError
    extend T::Sig

    sig { returns(String) }
    attr_reader :path

    sig { returns(T.nilable(Integer)) }
    attr_reader :line, :column

    sig { params(path: String, message: String, line: T.nilable(Integer), column: T.nilable(Integer)).void }
    def initialize(path, message, line = nil, column = nil)
      @path = T.let(path, String)
      @line = T.let(line, T.nilable(Integer))
      @column = T.let(column, T.nilable(Integer))
      super(message)
    end

    sig { returns(String) }
    def location
      @line ? "#{@path}:#{@line}:#{@column || 1}" : @path
    end
  end

  class Node
    extend T::Sig

    sig { returns(Integer) }
    attr_reader :line, :column

    sig { params(line: Integer, column: Integer).void }
    def initialize(line, column)
      @line = T.let(line, Integer)
      @column = T.let(column, Integer)
    end

    sig { returns(T.untyped) }
    def to_ruby
      nil
    end
  end

  class ScalarNode < Node
    extend T::Sig

    sig { returns(T.untyped) }
    attr_reader :value

    sig { returns(String) }
    attr_reader :raw_text

    sig { returns(Symbol) }
    attr_reader :style

    sig { params(value: T.untyped, raw_text: String, style: Symbol, line: Integer, column: Integer).void }
    def initialize(value, raw_text, style, line, column)
      super(line, column)
      @value = T.let(value, T.untyped)
      @raw_text = T.let(raw_text, String)
      @style = T.let(style, Symbol)
    end

    sig { returns(T::Boolean) }
    def plain?
      @style == :plain
    end

    sig { override.returns(T.untyped) }
    def to_ruby
      @value
    end
  end

  class SequenceNode < Node
    extend T::Sig

    sig { returns(T::Array[Node]) }
    attr_reader :items

    sig { params(items: T::Array[Node], line: Integer, column: Integer).void }
    def initialize(items, line, column)
      super(line, column)
      @items = T.let(items, T::Array[Node])
    end

    sig { override.returns(T::Array[T.untyped]) }
    def to_ruby
      @items.map(&:to_ruby)
    end
  end

  class MappingNode < Node
    extend T::Sig

    sig { returns(T::Array[[ScalarNode, Node]]) }
    attr_reader :entries

    sig { params(entries: T::Array[[ScalarNode, Node]], line: Integer, column: Integer).void }
    def initialize(entries, line, column)
      super(line, column)
      @entries = T.let(entries, T::Array[[ScalarNode, Node]])
    end

    sig { params(key: String).returns(T.nilable(ScalarNode)) }
    def key_node(key)
      @entries.each do |entry_key, _entry_value|
        return entry_key if entry_key.value == key
      end
      nil
    end

    sig { params(key: String).returns(T.nilable(Node)) }
    def value_node(key)
      @entries.each do |entry_key, entry_value|
        return entry_value if entry_key.value == key
      end
      nil
    end

    sig { override.returns(T::Hash[String, T.untyped]) }
    def to_ruby
      result = T.let({}, T::Hash[String, T.untyped])
      @entries.each do |entry_key, entry_value|
        key_string = T.cast(entry_key.value, String)
        result[key_string] = entry_value.to_ruby
      end
      result
    end
  end

  class Parser
    extend T::Sig

    TRUE_PLAIN = T.let(%w[true True TRUE yes Yes YES on On ON].freeze, T::Array[String])
    FALSE_PLAIN = T.let(%w[false False FALSE no No NO off Off OFF].freeze, T::Array[String])
    NULL_PLAIN = T.let(%w[null Null NULL ~].freeze, T::Array[String])
    FLOW_STOP_CHARS = T.let([",", "]", "}", "[", "{"].freeze, T::Array[String])
    DISALLOWED_KEY_STARTS = T.let(["#", "[", "]", "{", "}", ",", "&", "*", "!", "|", ">", "?", "@", "`"].freeze, T::Array[String])

    sig { params(content: String, path: String).void }
    def initialize(content, path)
      @path = T.let(path, String)
      raise Error.new(path, "invalid YAML: invalid UTF-8 encoding", 1, 1) unless content.valid_encoding?

      normalized = content.delete_prefix("\uFEFF").gsub("\r\n", "\n").gsub("\r", "\n")
      @chars = T.let(normalized.chars, T::Array[String])
      @pos = T.let(0, Integer)
      @line = T.let(1, Integer)
      @col = T.let(1, Integer)
    end

    sig { returns(MappingNode) }
    def parse_single_mapping
      skip_blank_and_comment_lines
      raise Error.new(@path, "config must contain exactly one YAML document", 1, 1) if eof?

      root = T.let(nil, T.nilable(Node))
      marker = document_marker_at_col1
      if marker == :end
        raise Error.new(@path, "invalid YAML: unexpected document end marker '...'", @line, @col)
      elsif marker == :start
        start_line = @line
        start_col = @col
        advance_count(3)
        skip_spaces_only
        if peek == "#"
          skip_to_eol
          advance_eol
          root = parse_document_body(start_line, start_col)
        elsif at_eol_or_eof?
          advance_eol if peek == "\n"
          root = parse_document_body(start_line, start_col)
        else
          root = parse_inline_document_after_marker
        end
      else
        root = parse_document_body(@line, @col)
      end

      skip_blank_and_comment_lines
      unless eof?
        trailing_marker = document_marker_at_col1
        if trailing_marker == :end
          advance_count(3)
          skip_spaces_only
          if peek == "#"
            skip_to_eol
          elsif !at_eol_or_eof?
            raise Error.new(@path, "invalid YAML: unexpected content after document end marker", @line, @col)
          end
          advance_eol if peek == "\n"
          skip_blank_and_comment_lines
          unless eof?
            raise Error.new(@path, "config must contain exactly one YAML document", @line, @col)
          end
        elsif trailing_marker == :start
          raise Error.new(@path, "config must contain exactly one YAML document", @line, @col)
        else
          raise Error.new(@path, "invalid YAML: unexpected content at line #{@line}", @line, @col)
        end
      end

      unless root.is_a?(MappingNode)
        raise Error.new(@path, "config must be a mapping", root.line, root.column)
      end
      root
    end

    private

    sig { returns(T::Boolean) }
    def eof?
      @pos >= @chars.length
    end

    sig { params(offset: Integer).returns(T.nilable(String)) }
    def peek(offset = 0)
      index = @pos + offset
      return nil if index < 0 || index >= @chars.length

      @chars[index]
    end

    sig { params(index: Integer).returns(T.nilable(String)) }
    def char_at(index)
      return nil if index < 0 || index >= @chars.length

      @chars[index]
    end

    sig { returns(T.nilable(String)) }
    def advance
      ch = peek
      return nil unless ch

      @pos += 1
      if ch == "\n"
        @line += 1
        @col = 1
      else
        @col += 1
      end
      ch
    end

    sig { params(count: Integer).void }
    def advance_count(count)
      count.times { advance }
    end

    sig { void }
    def advance_eol
      advance if peek == "\n"
    end

    sig { returns(T::Boolean) }
    def at_eol_or_eof?
      ch = peek
      ch.nil? || ch == "\n"
    end

    sig { void }
    def skip_spaces_only
      advance while peek == " "
    end

    sig { void }
    def skip_horizontal_ws
      while (ch = peek) == " " || ch == "\t"
        advance
      end
    end

    sig { void }
    def skip_to_eol
      advance while (ch = peek) && ch != "\n"
    end

    sig { void }
    def skip_blank_and_comment_lines
      until eof?
        if @col == 1
          scan = @pos
          col = 1
          while (ch = char_at(scan)) == " "
            scan += 1
            col += 1
          end
          if char_at(scan) == "\t"
            # Check if anything non-whitespace follows on this line
            look = scan
            lch = T.let(char_at(look), T.nilable(String))
            while lch == " " || lch == "\t"
              look += 1
              lch = char_at(look)
            end
            unless lch.nil? || lch == "\n"
              raise Error.new(@path, "invalid YAML: tabs are not allowed for indentation", @line, col)
            end
            @col += (look - @pos)
            @pos = look
            advance_eol
            next
          end
          next_ch = char_at(scan)
          if next_ch.nil?
            @pos = scan
            @col = col
            break
          elsif next_ch == "\n"
            @pos = scan + 1
            @line += 1
            @col = 1
            next
          elsif next_ch == "#"
            @pos = scan
            @col = col
            skip_to_eol
            advance_eol
            next
          else
            break
          end
        else
          skip_spaces_only
          if peek == "#"
            skip_to_eol
            advance_eol
          elsif peek == "\n"
            advance_eol
          else
            break
          end
        end
      end
    end

    sig { returns(T.nilable(Symbol)) }
    def document_marker_at_col1
      return nil unless @col == 1

      c0 = peek(0)
      c1 = peek(1)
      c2 = peek(2)
      c3 = peek(3)
      trailing_ok = c3.nil? || c3 == " " || c3 == "\t" || c3 == "\n"
      return nil unless trailing_ok
      return :start if c0 == "-" && c1 == "-" && c2 == "-"
      return :end if c0 == "." && c1 == "." && c2 == "."

      nil
    end

    sig { returns(Integer) }
    def peek_indent
      scan = @pos
      col = @col
      while (ch = char_at(scan)) == " "
        scan += 1
        col += 1
      end
      if char_at(scan) == "\t"
        raise Error.new(@path, "invalid YAML: tabs are not allowed for indentation", @line, col)
      end
      scan - @pos
    end

    sig { params(fallback_line: Integer, fallback_col: Integer).returns(Node) }
    def parse_document_body(fallback_line, fallback_col)
      skip_blank_and_comment_lines
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) if eof?

      marker = document_marker_at_col1
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) if marker == :end
      if marker == :start
        raise Error.new(@path, "config must contain exactly one YAML document", @line, @col)
      end

      indent = peek_indent
      advance_count(indent)
      parse_block_node(indent)
    end

    sig { returns(Node) }
    def parse_inline_document_after_marker
      check_disallowed_indicator!
      ch = peek
      if ch == "["
        node = parse_flow_sequence
        expect_line_end!
        return node
      elsif ch == "{"
        node = parse_flow_mapping
        expect_line_end!
        return node
      elsif ch == "-" && (peek(1).nil? || peek(1) == " " || peek(1) == "\n")
        return parse_block_sequence(@col - 1)
      elsif mapping_entry_at_pos?(@pos)
        return parse_block_mapping(@col - 1)
      end

      node = parse_inline_scalar(flow: false)
      expect_line_end!
      node
    end

    sig { params(indent: Integer).returns(Node) }
    def parse_block_node(indent)
      check_disallowed_indicator!
      ch = peek
      if ch == "["
        node = parse_flow_sequence
        expect_line_end!
        return node
      elsif ch == "{"
        node = parse_flow_mapping
        expect_line_end!
        return node
      elsif sequence_item_at_pos?(@pos)
        return parse_block_sequence(indent)
      elsif mapping_entry_at_pos?(@pos)
        return parse_block_mapping(indent)
      end

      node = parse_inline_scalar(flow: false)
      expect_line_end!
      node
    end

    sig { void }
    def check_disallowed_indicator!
      ch = peek
      return unless ch

      nxt = peek(1)
      if ch == "&"
        raise Error.new(@path, "invalid YAML: anchors are not supported", @line, @col)
      elsif ch == "*"
        raise Error.new(@path, "invalid YAML: aliases are not supported", @line, @col)
      elsif ch == "!"
        raise Error.new(@path, "invalid YAML: explicit tags are not supported", @line, @col)
      elsif (ch == "|" || ch == ">") && (nxt.nil? || nxt == " " || nxt == "\t" || nxt == "\n" || nxt == "+" || nxt == "-" || nxt.match?(/\A[0-9]\z/))
        raise Error.new(@path, "invalid YAML: block scalars are not supported", @line, @col)
      end
    end

    sig { params(pos: Integer).returns(T::Boolean) }
    def sequence_item_at_pos?(pos)
      return false unless char_at(pos) == "-"

      nxt = char_at(pos + 1)
      nxt.nil? || nxt == " " || nxt == "\t" || nxt == "\n"
    end

    sig { params(pos: Integer).returns(T::Boolean) }
    def mapping_entry_at_pos?(pos)
      ch = char_at(pos)
      return false if ch.nil? || ch == "\n"

      if ch == '"' || ch == "'"
        after = skip_quoted_lookahead(pos, ch)
        return false unless after

        while char_at(after) == " " || char_at(after) == "\t"
          after += 1
        end
        return char_at(after) == ":" && colon_boundary?(char_at(after + 1))
      end

      return false if DISALLOWED_KEY_STARTS.include?(ch)
      return false if sequence_item_at_pos?(pos)

      idx = pos
      while (cur = char_at(idx)) && cur != "\n"
        if cur == "#" && idx > pos && (char_at(idx - 1) == " " || char_at(idx - 1) == "\t")
          return false
        end
        if cur == ":" && colon_boundary?(char_at(idx + 1))
          return true
        end
        idx += 1
      end
      false
    end

    sig { params(ch: T.nilable(String)).returns(T::Boolean) }
    def colon_boundary?(ch)
      ch.nil? || ch == " " || ch == "\t" || ch == "\n"
    end

    sig { params(pos: Integer, quote: String).returns(T.nilable(Integer)) }
    def skip_quoted_lookahead(pos, quote)
      idx = pos + 1
      while (ch = char_at(idx))
        return nil if ch == "\n"

        if quote == '"'
          if ch == "\\"
            idx += 2
            next
          elsif ch == '"'
            return idx + 1
          end
        else
          if ch == "'"
            if char_at(idx + 1) == "'"
              idx += 2
              next
            end
            return idx + 1
          end
        end
        idx += 1
      end
      nil
    end

    sig { params(expected_indent: Integer).returns(MappingNode) }
    def parse_block_mapping(expected_indent)
      entries = T.let([], T::Array[[ScalarNode, Node]])
      seen = T.let({}, T::Hash[String, T::Boolean])
      map_line = @line
      map_col = @col

      loop do
        unless entries.empty?
          skip_blank_and_comment_lines
          break if eof?
          break unless document_marker_at_col1.nil?

          indent = peek_indent
          break if indent < expected_indent
          if indent > expected_indent
            advance_count(indent)
            raise Error.new(@path, "invalid YAML: unexpected indentation", @line, @col)
          end
          advance_count(indent)
        end

        unless mapping_entry_at_pos?(@pos)
          raise Error.new(@path, "invalid YAML: expected mapping entry", @line, @col)
        end

        key_node = parse_mapping_key(flow: false)
        unless key_node.value.is_a?(String)
          raise Error.new(@path, "mapping keys must be strings", key_node.line, key_node.column)
        end
        key_str = T.cast(key_node.value, String)
        if seen[key_str]
          raise Error.new(@path, "duplicate key '#{key_str}' in config", key_node.line, key_node.column)
        end
        seen[key_str] = true

        skip_horizontal_ws
        unless peek == ":" && colon_boundary?(peek(1))
          raise Error.new(@path, "invalid YAML: expected ':' after mapping key", @line, @col)
        end
        colon_line = @line
        colon_col = @col
        advance
        skip_horizontal_ws

        value_node = T.let(nil, T.nilable(Node))
        if peek == "#"
          skip_to_eol
          advance_eol
          value_node = parse_mapping_block_value(expected_indent, colon_line, colon_col)
        elsif at_eol_or_eof?
          advance_eol if peek == "\n"
          value_node = parse_mapping_block_value(expected_indent, colon_line, colon_col)
        else
          check_disallowed_indicator!
          if peek == "["
            value_node = parse_flow_sequence
            expect_line_end!
          elsif peek == "{"
            value_node = parse_flow_mapping
            expect_line_end!
          else
            value_node = parse_inline_scalar(flow: false)
            expect_line_end!
          end
        end

        entries << [key_node, value_node]
      end

      MappingNode.new(entries, map_line, map_col)
    end

    sig { params(parent_indent: Integer, fallback_line: Integer, fallback_col: Integer).returns(Node) }
    def parse_mapping_block_value(parent_indent, fallback_line, fallback_col)
      skip_blank_and_comment_lines
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) if eof?
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) unless document_marker_at_col1.nil?

      next_indent = peek_indent
      if next_indent > parent_indent
        advance_count(next_indent)
        return parse_block_node(next_indent)
      elsif next_indent == parent_indent
        # YAML allows a block sequence at the same indentation as its parent mapping key
        look_pos = @pos + next_indent
        if sequence_item_at_pos?(look_pos)
          advance_count(next_indent)
          return parse_block_sequence(next_indent)
        end
      end

      ScalarNode.new(nil, "", :plain, fallback_line, fallback_col)
    end

    sig { params(expected_indent: Integer).returns(SequenceNode) }
    def parse_block_sequence(expected_indent)
      items = T.let([], T::Array[Node])
      seq_line = @line
      seq_col = @col

      loop do
        unless items.empty?
          skip_blank_and_comment_lines
          break if eof?
          break unless document_marker_at_col1.nil?

          indent = peek_indent
          break if indent < expected_indent
          if indent > expected_indent
            advance_count(indent)
            raise Error.new(@path, "invalid YAML: unexpected indentation", @line, @col)
          end
          break unless sequence_item_at_pos?(@pos + indent)

          advance_count(indent)
        end

        dash_line = @line
        dash_col = @col
        advance # '-'
        if peek == "\t"
          raise Error.new(@path, "invalid YAML: tabs are not allowed after sequence indicator", @line, @col)
        end

        if peek == " "
          skip_spaces_only
          if peek == "\t"
            raise Error.new(@path, "invalid YAML: tabs are not allowed for indentation", @line, @col)
          end
        end

        if peek == "#"
          skip_to_eol
          advance_eol
          items << parse_sequence_block_item(expected_indent, dash_line, dash_col)
        elsif at_eol_or_eof?
          advance_eol if peek == "\n"
          items << parse_sequence_block_item(expected_indent, dash_line, dash_col)
        else
          check_disallowed_indicator!
          item_indent = @col - 1
          if peek == "["
            node = parse_flow_sequence
            expect_line_end!
            items << node
          elsif peek == "{"
            node = parse_flow_mapping
            expect_line_end!
            items << node
          elsif sequence_item_at_pos?(@pos)
            items << parse_block_sequence(item_indent)
          elsif mapping_entry_at_pos?(@pos)
            items << parse_block_mapping(item_indent)
          else
            node = parse_inline_scalar(flow: false)
            expect_line_end!
            items << node
          end
        end
      end

      SequenceNode.new(items, seq_line, seq_col)
    end

    sig { params(seq_indent: Integer, fallback_line: Integer, fallback_col: Integer).returns(Node) }
    def parse_sequence_block_item(seq_indent, fallback_line, fallback_col)
      skip_blank_and_comment_lines
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) if eof?
      return ScalarNode.new(nil, "", :plain, fallback_line, fallback_col) unless document_marker_at_col1.nil?

      next_indent = peek_indent
      if next_indent > seq_indent
        advance_count(next_indent)
        return parse_block_node(next_indent)
      end

      ScalarNode.new(nil, "", :plain, fallback_line, fallback_col)
    end

    sig { returns(SequenceNode) }
    def parse_flow_sequence
      start_line = @line
      start_col = @col
      advance # '['
      items = T.let([], T::Array[Node])

      skip_flow_whitespace_and_comments
      if peek == "]"
        advance
        return SequenceNode.new(items, start_line, start_col)
      end

      loop do
        skip_flow_whitespace_and_comments
        if eof?
          raise Error.new(@path, "invalid YAML: unterminated flow sequence", start_line, start_col)
        end
        break if peek == "]"

        if peek == ","
          raise Error.new(@path, "invalid YAML: unexpected ',' in flow sequence", @line, @col)
        end

        check_disallowed_indicator!
        item = if peek == "["
                 parse_flow_sequence
               elsif peek == "{"
                 parse_flow_mapping
               else
                 parse_inline_scalar(flow: true)
               end
        items << item

        skip_flow_whitespace_and_comments
        if peek == ","
          advance
          skip_flow_whitespace_and_comments
          if peek == "]"
            advance
            break
          end
        elsif peek == "]"
          advance
          break
        elsif eof?
          raise Error.new(@path, "invalid YAML: unterminated flow sequence", start_line, start_col)
        else
          raise Error.new(@path, "invalid YAML: expected ',' or ']' in flow sequence", @line, @col)
        end
      end

      SequenceNode.new(items, start_line, start_col)
    end

    sig { returns(MappingNode) }
    def parse_flow_mapping
      start_line = @line
      start_col = @col
      advance # '{'
      entries = T.let([], T::Array[[ScalarNode, Node]])
      seen = T.let({}, T::Hash[String, T::Boolean])

      skip_flow_whitespace_and_comments
      if peek == "}"
        advance
        return MappingNode.new(entries, start_line, start_col)
      end

      loop do
        skip_flow_whitespace_and_comments
        if eof?
          raise Error.new(@path, "invalid YAML: unterminated flow mapping", start_line, start_col)
        end
        break if peek == "}"

        if peek == ","
          raise Error.new(@path, "invalid YAML: unexpected ',' in flow mapping", @line, @col)
        end

        check_disallowed_indicator!
        if peek == "[" || peek == "{"
          raise Error.new(@path, "mapping keys must be strings", @line, @col)
        end

        key_node = parse_mapping_key(flow: true)
        unless key_node.value.is_a?(String)
          raise Error.new(@path, "mapping keys must be strings", key_node.line, key_node.column)
        end
        key_str = T.cast(key_node.value, String)
        if seen[key_str]
          raise Error.new(@path, "duplicate key '#{key_str}' in config", key_node.line, key_node.column)
        end
        seen[key_str] = true

        skip_flow_whitespace_and_comments
        unless peek == ":"
          raise Error.new(@path, "invalid YAML: expected ':' after mapping key", @line, @col)
        end
        colon_line = @line
        colon_col = @col
        advance
        skip_flow_whitespace_and_comments

        value_node = if peek == "," || peek == "}"
                       ScalarNode.new(nil, "", :plain, colon_line, colon_col)
                     elsif eof?
                       raise Error.new(@path, "invalid YAML: unterminated flow mapping", start_line, start_col)
                     else
                       check_disallowed_indicator!
                       if peek == "["
                         parse_flow_sequence
                       elsif peek == "{"
                         parse_flow_mapping
                       else
                         parse_inline_scalar(flow: true)
                       end
                     end

        entries << [key_node, value_node]
        skip_flow_whitespace_and_comments
        if peek == ","
          advance
          skip_flow_whitespace_and_comments
          if peek == "}"
            advance
            break
          end
        elsif peek == "}"
          advance
          break
        elsif eof?
          raise Error.new(@path, "invalid YAML: unterminated flow mapping", start_line, start_col)
        else
          raise Error.new(@path, "invalid YAML: expected ',' or '}' in flow mapping", @line, @col)
        end
      end

      MappingNode.new(entries, start_line, start_col)
    end

    sig { void }
    def skip_flow_whitespace_and_comments
      until eof?
        ch = peek
        if ch == " " || ch == "\t" || ch == "\n"
          advance
        elsif ch == "#"
          skip_to_eol
        else
          break
        end
      end
    end

    sig { params(flow: T::Boolean).returns(ScalarNode) }
    def parse_mapping_key(flow:)
      check_disallowed_indicator!
      ch = peek
      return parse_double_quoted_scalar if ch == '"'
      return parse_single_quoted_scalar if ch == "'"

      start_line = @line
      start_col = @col
      buf = +""
      while (cur = peek) && cur != "\n"
        if cur == "#" && !buf.empty? && (buf.end_with?(" ") || buf.end_with?("\t"))
          break
        end
        if cur == ":" && (colon_boundary?(peek(1)) || (flow && (peek(1) == "," || peek(1) == "}")))
          break
        end
        if flow && FLOW_STOP_CHARS.include?(cur)
          break
        end
        buf << T.must(advance)
      end

      raw = trim_trailing_ws(buf)
      value = interpret_plain_scalar(raw, start_line, start_col)
      ScalarNode.new(value, raw, :plain, start_line, start_col)
    end

    sig { params(flow: T::Boolean).returns(ScalarNode) }
    def parse_inline_scalar(flow:)
      ch = peek
      return parse_double_quoted_scalar if ch == '"'
      return parse_single_quoted_scalar if ch == "'"

      start_line = @line
      start_col = @col
      buf = +""
      while (cur = peek) && cur != "\n"
        if cur == "#" && !buf.empty? && (buf.end_with?(" ") || buf.end_with?("\t"))
          break
        end
        if flow && FLOW_STOP_CHARS.include?(cur)
          break
        end
        if cur == ":" && colon_boundary?(peek(1))
          raise Error.new(@path, "invalid YAML: mapping values are not allowed in this context", @line, @col)
        end
        buf << T.must(advance)
      end

      raw = trim_trailing_ws(buf)
      value = interpret_plain_scalar(raw, start_line, start_col)
      ScalarNode.new(value, raw, :plain, start_line, start_col)
    end

    sig { returns(ScalarNode) }
    def parse_single_quoted_scalar
      start_line = @line
      start_col = @col
      advance # opening '\''
      buf = +""

      loop do
        ch = peek
        raise Error.new(@path, "invalid YAML: unterminated single-quoted string", start_line, start_col) unless ch

        if ch == "'"
          advance
          if peek == "'"
            advance
            buf << "'"
            next
          end
          return ScalarNode.new(buf, buf, :single_quoted, start_line, start_col)
        elsif ch == "\n"
          raise Error.new(@path, "invalid YAML: unterminated single-quoted string", start_line, start_col) unless document_marker_at_col1_next_line_safe?
          advance
          # Fold newline inside multiline quoted scalar
          blank_count = 0
          loop do
            skip_spaces_only
            if peek == "\n"
              blank_count += 1
              advance
            else
              break
            end
          end
          buf << (blank_count > 0 ? ("\n" * blank_count) : " ")
        else
          buf << T.must(advance)
        end
      end
    end

    sig { returns(ScalarNode) }
    def parse_double_quoted_scalar
      start_line = @line
      start_col = @col
      advance # opening '"'
      buf = +""

      loop do
        ch = peek
        raise Error.new(@path, "invalid YAML: unterminated double-quoted string", start_line, start_col) unless ch

        if ch == '"'
          advance
          return ScalarNode.new(buf, buf, :double_quoted, start_line, start_col)
        elsif ch == "\\"
          esc_line = @line
          esc_col = @col
          advance # '\'
          esc = peek
          raise Error.new(@path, "invalid YAML: unterminated escape sequence", esc_line, esc_col) unless esc

          case esc
          when "\\"
            advance; buf << "\\"
          when "\""
            advance; buf << "\""
          when "/"
            advance; buf << "/"
          when "0"
            advance; buf << "\0"
          when "a"
            advance; buf << "\a"
          when "b"
            advance; buf << "\b"
          when "t"
            advance; buf << "\t"
          when "n"
            advance; buf << "\n"
          when "v"
            advance; buf << "\v"
          when "f"
            advance; buf << "\f"
          when "r"
            advance; buf << "\r"
          when "e"
            advance; buf << "\e"
          when " "
            advance; buf << " "
          when "N"
            advance; buf << "\u0085"
          when "_"
            advance; buf << "\u00A0"
          when "L"
            advance; buf << "\u2028"
          when "P"
            advance; buf << "\u2029"
          when "x"
            advance
            buf << read_hex_codepoint(2, esc_line, esc_col)
          when "u"
            advance
            buf << read_hex_codepoint(4, esc_line, esc_col)
          when "U"
            advance
            buf << read_hex_codepoint(8, esc_line, esc_col)
          when "\n"
            advance
            skip_spaces_only
          else
            raise Error.new(@path, "invalid YAML: unknown escape sequence '\\#{esc}'", esc_line, esc_col)
          end
        elsif ch == "\n"
          raise Error.new(@path, "invalid YAML: unterminated double-quoted string", start_line, start_col) unless document_marker_at_col1_next_line_safe?
          advance
          blank_count = 0
          loop do
            skip_spaces_only
            if peek == "\n"
              blank_count += 1
              advance
            else
              break
            end
          end
          buf << (blank_count > 0 ? ("\n" * blank_count) : " ")
        else
          buf << T.must(advance)
        end
      end
    end

    sig { returns(T::Boolean) }
    def document_marker_at_col1_next_line_safe?
      # Peek past \n to ensure we don't cross a --- or ... document boundary
      idx = @pos + 1
      c0 = char_at(idx)
      c1 = char_at(idx + 1)
      c2 = char_at(idx + 2)
      c3 = char_at(idx + 3)
      trailing = c3.nil? || c3 == " " || c3 == "\t" || c3 == "\n"
      return false if trailing && ((c0 == "-" && c1 == "-" && c2 == "-") || (c0 == "." && c1 == "." && c2 == "."))

      true
    end

    sig { params(digits: Integer, esc_line: Integer, esc_col: Integer).returns(String) }
    def read_hex_codepoint(digits, esc_line, esc_col)
      hex = +""
      digits.times do
        ch = peek
        unless ch && ch.match?(/\A[0-9a-fA-F]\z/)
          raise Error.new(@path, "invalid YAML: invalid unicode escape sequence", esc_line, esc_col)
        end
        hex << T.must(advance)
      end
      code = hex.to_i(16)
      code.chr(Encoding::UTF_8)
    rescue RangeError
      raise Error.new(@path, "invalid YAML: invalid unicode codepoint", esc_line, esc_col)
    end

    sig { params(raw: String).returns(String) }
    def trim_trailing_ws(raw)
      idx = raw.length
      idx -= 1 while idx > 0 && (raw[idx - 1] == " " || raw[idx - 1] == "\t")
      raw[0...idx].to_s
    end

    sig { params(raw: String, line: Integer, col: Integer).returns(T.untyped) }
    def interpret_plain_scalar(raw, line, col)
      return nil if raw.empty? || NULL_PLAIN.include?(raw)
      return true if TRUE_PLAIN.include?(raw)
      return false if FALSE_PLAIN.include?(raw)

      if raw.start_with?(":")
        raise Error.new(@path, "invalid YAML: symbols are not supported", line, col)
      end

      if /\A[+-]?(?:0|[1-9](?:_?[0-9])*)\z/.match?(raw)
        return raw.delete("_").to_i
      elsif /\A[+-]?0x[0-9a-fA-F](?:_?[0-9a-fA-F])*\z/.match?(raw)
        return raw.delete("_").to_i(16)
      elsif /\A[+-]?0[0-7](?:_?[0-7])*\z/.match?(raw)
        return raw.delete("_").to_i(8)
      elsif /\A[+-]?(?:[0-9](?:_?[0-9])*\.[0-9_]*|\.[0-9](?:_?[0-9])*)(?:[eE][+-]?[0-9]+)?\z/.match?(raw)
        return raw.delete("_").to_f
      elsif %w[.inf +.inf .Inf +.Inf .INF +.INF].include?(raw)
        return Float::INFINITY
      elsif %w[-.inf -.Inf -.INF].include?(raw)
        return -Float::INFINITY
      elsif %w[.nan .NaN .NAN].include?(raw)
        return Float::NAN
      end

      raw
    end

    sig { void }
    def expect_line_end!
      skip_horizontal_ws
      if peek == "#"
        skip_to_eol
      elsif !at_eol_or_eof?
        raise Error.new(@path, "invalid YAML: unexpected trailing tokens", @line, @col)
      end
      advance_eol if peek == "\n"
    end
  end

  extend T::Sig

  sig { params(content: String, path: String).returns(MappingNode) }
  def self.parse_single_mapping(content, path = "<unknown>")
    Parser.new(content, path).parse_single_mapping
  end

  sig { params(content: String, path: String).returns(T::Hash[String, T.untyped]) }
  def self.load_single_mapping(content, path = "<unknown>")
    parse_single_mapping(content, path).to_ruby
  end
end
