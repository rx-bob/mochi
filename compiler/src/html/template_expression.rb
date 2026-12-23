# typed: true

require "sorbet-runtime"
require "set"
require_relative "../tree-sitter/ruby_parser"
require_relative "goose_html"

module Mochi
  class TemplateSourceSpan
    extend T::Sig
    attr_reader :file, :line, :column, :end_line, :end_column, :length

    sig { params(file: String, line: Integer, column: Integer, end_line: Integer, end_column: Integer, length: Integer).void }
    def initialize(file:, line:, column:, end_line:, end_column:, length:)
      @file, @line, @column, @end_line, @end_column, @length = file, line, column, end_line, end_column, length
    end

    sig { returns(String) }
    def to_s = "#{@file}:#{@line}:#{@column}"

    sig { params(source: String, file: String, start_byte: Integer, end_byte: Integer).returns(TemplateSourceSpan) }
    def self.from_offsets(source, file, start_byte, end_byte)
      start_line, start_column = position(source, start_byte)
      end_line, end_column = position(source, end_byte)
      slice_len = [end_byte - start_byte, 0].max
      new(file: file, line: start_line, column: start_column, end_line: end_line, end_column: end_column, length: source.byteslice(start_byte, slice_len).to_s.length)
    end

    sig { params(line_starts: T::Array[Integer], source: String, file: String, start_byte: Integer, end_byte: Integer).returns(TemplateSourceSpan) }
    def self.from_offsets_indexed(line_starts, source, file, start_byte, end_byte)
      start_line, start_column = position_indexed(line_starts, source.bytesize, start_byte)
      end_line, end_column = position_indexed(line_starts, source.bytesize, end_byte)
      slice_len = [end_byte - start_byte, 0].max
      new(file: file, line: start_line, column: start_column, end_line: end_line, end_column: end_column, length: source.byteslice(start_byte, slice_len).to_s.length)
    end

    sig { params(line_starts: T::Array[Integer], size: Integer, byte_offset: Integer).returns([Integer, Integer]) }
    def self.position_indexed(line_starts, size, byte_offset)
      clamped = byte_offset.clamp(0, size)
      upper = line_starts.bsearch_index { |start| start > clamped }
      row = upper ? upper - 1 : line_starts.length - 1
      [row + 1, clamped - T.must(line_starts[row]) + 1]
    end
    private_class_method :position_indexed

    sig { params(source: String, byte_offset: Integer).returns([Integer, Integer]) }
    def self.position(source, byte_offset)
      clamped = byte_offset.clamp(0, source.bytesize)
      prefix = source.byteslice(0, clamped).to_s
      line = prefix.count("\n") + 1
      last_nl = prefix.b.rindex("\n")
      column = last_nl ? clamped - last_nl : clamped + 1
      [line, column]
    end
    private_class_method :position
  end

  class TemplateExpressionError < StandardError
    extend T::Sig
    sig { returns(T.nilable(TemplateSourceSpan)) }
    attr_reader :span

    sig { params(message: String, span: T.nilable(TemplateSourceSpan)).void }
    def initialize(message, span = nil)
      @span = span
      super(span ? "#{span}: #{message}" : message)
    end
  end

  class TemplateExpression
    extend T::Sig
    attr_reader :source, :template_start, :template_end, :context, :scope, :span

    sig { params(source: String, template_start: Integer, template_end: Integer, context: String, scope: T::Array[String], span: T.nilable(TemplateSourceSpan)).void }
    def initialize(source:, template_start:, template_end:, context:, scope: [], span: nil)
      @source, @template_start, @template_end, @context, @scope, @span = source, template_start, template_end, context, scope, span
    end

    sig { params(template: String).returns(String) }
    def full_text(template) = template.byteslice(@template_start, [@template_end - @template_start, 0].max).to_s
  end

  class TemplateSourceLocator
    extend T::Sig
    sig { params(source: String, file: String, window_start: Integer, window_end: T.nilable(Integer)).void }
    def initialize(source, file, window_start = 0, window_end = nil)
      @source, @file = T.let(source, String), T.let(file, String)
      @window_start = T.let(window_start.clamp(0, source.bytesize), Integer)
      @window_end = T.let((window_end || source.bytesize).clamp(@window_start, source.bytesize), Integer)
      @branch_cursor = T.let(@window_start, Integer)
      @row_cursor = T.let(@window_start, Integer)
      @line_starts = T.let(nil, T.nilable(T::Array[Integer]))
    end

    sig { params(start_byte: Integer, end_byte: Integer).returns(TemplateSourceSpan) }
    def span_for_offsets(start_byte, end_byte)
      @line_starts ||= TreeSitter::PrismAdapter::Tree.build_line_starts(@source)
      TemplateSourceSpan.from_offsets_indexed(T.must(@line_starts), @source, @file, start_byte, end_byte)
    end

    sig { params(text: String, fallback_offset: Integer).returns(TemplateSourceSpan) }
    def locate(text, fallback_offset = 0)
      matched = text
      match = find_from(matched, @window_start)
      if !match && !text.strip.empty?
        matched = text.strip
        match = find_from(matched, @window_start)
      end
      start = match || (@window_start + fallback_offset).clamp(@window_start, @window_end)
      span_for_offsets(start, match ? start + matched.bytesize : start)
    end

    sig { params(text: String, fallback_offset: Integer).returns(TemplateSourceSpan) }
    def locate_branch(text, fallback_offset = 0) = locate_cursor(text, fallback_offset, :branch)
    sig { params(text: String, fallback_offset: Integer).returns(TemplateSourceSpan) }
    def locate_row(text, fallback_offset = 0) = locate_cursor(text, fallback_offset, :row)

    private
    sig { params(text: String, fallback_offset: Integer, lane: Symbol).returns(TemplateSourceSpan) }
    def locate_cursor(text, fallback_offset, lane)
      cursor = lane == :branch ? @branch_cursor : @row_cursor
      stripped = text.strip
      matched = text
      matched = stripped unless find_from(text, cursor)
      found = find_from(matched, cursor)
      # Conditional branches are lowered recursively, which can visit a later
      # row before an earlier row outside the branch. Keep a monotonic cursor,
      # but fall back to the source window when that ordering exhausts it.
      if !found && cursor > @window_start
        matched = text
        matched = stripped unless find_from(text, @window_start)
        found = find_from(matched, @window_start)
      end
      if found
        next_cursor = [cursor, found + 1].max
        lane == :branch ? @branch_cursor = next_cursor : @row_cursor = next_cursor
        return span_for_offsets(found, found + matched.bytesize)
      end
      position = (@window_start + fallback_offset).clamp(@window_start, @window_end)
      span_for_offsets(position, position)
    end

    sig { params(text: String, start_at: Integer).returns(T.nilable(Integer)) }
    def find_from(text, start_at)
      return nil if text.empty?
      start = start_at.clamp(@window_start, @window_end)
      window = @source.byteslice(start, [@window_end - start, 0].max).to_s
      index = window.b.index(text.b)
      return nil unless index
      start + index
    end
  end

  class TemplateExpressionParser
    extend T::Sig
    TRUSTED_MARKUP_PREFIX = "Mochi.raw("
    REJECTED_NODE_TYPES = T.let(%w[assignment operator_assignment subshell block do_block lambda method singleton_method class module if unless case while until for begin rescue ensure return yield break next redo retry super forward_argument].to_set.freeze, T::Set[String])

    sig { params(locator: T.nilable(TemplateSourceLocator)).void }
    def initialize(locator = nil)
      @parser = T.let(TreeSitter::RubyParser.new, TreeSitter::RubyParser)
      @locator = T.let(locator, T.nilable(TemplateSourceLocator))
    end

    sig { returns(T.nilable(TemplateSourceLocator)) }
    attr_reader :locator

    sig { params(template: String, context: String, scope: T::Array[String], validate: T::Boolean).returns(T::Array[TemplateExpression]) }
    def scan(template, context, scope = [], validate: true)
      expressions = T.let([], T::Array[TemplateExpression])
      index = 0
      while index < template.bytesize
        byte = T.must(template.getbyte(index))
        if byte == 123
          if template.getbyte(index + 1) == 123
            index += 2
            next
          end
          close = self.class.matching_brace(template, index)
          unless close
            snippet = template.byteslice(index, [40, template.bytesize - index].min).to_s
            raise TemplateExpressionError.new("unclosed template placeholder near #{snippet.inspect}", @locator&.locate(snippet, index))
          end
          start = index + 1
          start += 1 while start < close && self.class.whitespace?(T.must(template.getbyte(start)))
          finish = close
          finish -= 1 while finish > start && self.class.whitespace?(T.must(template.getbyte(finish - 1)))
          if start == finish
            raise TemplateExpressionError.new("empty template placeholder", @locator&.locate(template.byteslice(index, [close - index + 1, 0].max).to_s, index))
          end
          source = template.byteslice(start, [finish - start, 0].max).to_s
          expression = TemplateExpression.new(source: source, template_start: index, template_end: close + 1, context: context, scope: scope.dup, span: @locator&.locate(source, index))
          validate!(expression) if validate
          expressions << expression
          index = close + 1
        elsif byte == 125
          if template.getbyte(index + 1) == 125
            index += 2
            next
          end
          raise TemplateExpressionError.new("stray '}' in template", @locator&.locate("}", index))
        elsif byte == 35 && template.getbyte(index + 1) == 123
          raise TemplateExpressionError.new(%q(Ruby string interpolation \#{...} is not supported in templates; use {@ivar} or {helper}), @locator&.locate("\#{", index))
        else
          index += 1
        end
      end
      expressions
    end

    sig { params(content: String).returns([String, T::Array[String]]) }
    def parse_call(content)
      text = content.strip
      open = find_unquoted(text, 40)
      unless open
        validate_source!(text, "template expression") unless text.empty?
        return [text, []]
      end
      close = self.class.matching_delimiter(text, open, 40, 41)
      return [text, []] unless close && close == text.bytesize - 1
      method_name = text.byteslice(0, open).to_s.strip
      return [text, []] if method_name.empty?
      [method_name, self.class.split_arguments(text.byteslice(open + 1, [close - open - 1, 0].max).to_s)]
    end

    sig { params(expression: TemplateExpression).void }
    def validate!(expression)
      source = expression.source.strip
      return if source.empty?
      if RUBY_ENGINE == "spinel"
        return if /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(source)
        return if Prism::Bridge.mochi_prism_validate_expr(source, source.bytesize).empty?
      end
      tree = @parser.parse(source)
      root = tree.root_node
      if root.has_error?
        validate_node(root.named_child(0), expression) if root.named_child_count >= 1
        raise TemplateExpressionError.new("invalid Ruby expression #{source.inspect} in #{expression.context}", expression.span)
      end
      if root.named_child_count != 1
        raise TemplateExpressionError.new("template expression must be one Ruby expression, got #{source.inspect}", expression.span)
      end
      validate_node(root.named_child(0), expression)
    end

    sig { params(source: String, context: String).void }
    def validate_source!(source, context)
      span = @locator&.locate(source)
      validate!(TemplateExpression.new(source: source, template_start: 0, template_end: source.bytesize, context: context, span: span))
    end

    sig { params(source: String).returns(T::Boolean) }
    def hash_literal_intent?(source)
      root = @parser.parse(source).root_node
      return false unless root.named_child_count == 1
      node = root.named_child(0)
      return false unless node.type == "hash"
      return true unless node.has_error?
      found = T.let(false, T::Boolean)
      node.each_named_child { |child| found = true if child.type == "pair" || child.type == "hash_splat_argument" }
      found
    end

    sig { params(text: String).returns(T::Array[String]) }
    def split_arguments(text) = self.class.split_arguments(text)

    sig { params(text: String).returns(T::Array[String]) }
    def self.split_arguments(text)
      arguments = T.let([], T::Array[String])
      start = T.let(0, Integer)
      index = 0
      depths = T.let([0, 0, 0], T::Array[Integer])
      while index < text.bytesize
        byte = T.must(text.getbyte(index))
        if [39, 34, 96].include?(byte)
          index = skip_quoted(text, index)
        elsif byte == 37 && (finish = percent_literal_end(text, index))
          index = finish
        elsif [40, 41, 91, 93, 123, 125].include?(byte)
          slot, delta = case byte
                        when 40 then [0, 1]
                        when 41 then [0, -1]
                        when 91 then [1, 1]
                        when 93 then [1, -1]
                        when 123 then [2, 1]
                        else [2, -1]
                        end
          depths[slot] = [T.must(depths[slot]) + delta, 0].max
          index += 1
        elsif byte == 44 && depths.all?(&:zero?)
          segment = text.byteslice(start, [index - start, 0].max).to_s.strip
          arguments << segment unless segment.empty?
          start = index + 1
          index += 1
        else
          index += 1
        end
      end
      final_segment = text.byteslice(start, [text.bytesize - start, 0].max).to_s.strip
      arguments << final_segment unless final_segment.empty?
      arguments
    end

    sig { params(source: String).returns(T.nilable(String)) }
    def self.trusted_markup_source(source)
      stripped = source.strip
      return nil unless stripped.start_with?(TRUSTED_MARKUP_PREFIX)
      open = TRUSTED_MARKUP_PREFIX.bytesize - 1
      close = matching_delimiter(stripped, open, 40, 41)
      return nil unless close && close == stripped.bytesize - 1
      inner = stripped.byteslice(open + 1, [close - open - 1, 0].max).to_s.strip
      inner.empty? ? nil : inner
    end

    sig { params(text: String, open: Integer).returns(T.nilable(Integer)) }
    def self.matching_brace(text, open) = matching_delimiter(text, open, 123, 125)

    sig { params(template: String).returns(String) }
    def html_safe(template)
      return template unless template.include?("{") || template.include?("}")
      if RUBY_ENGINE == "spinel"
        raw = GooseHtmlBridge.mochi_goose_tpl_html_safe(template, template.bytesize)
        return raw unless raw.bytesize == 1 && raw.getbyte(0) == 1
      end
      cursor = T.let(0, Integer)
      output = +""
      scan(template, "template", validate: false).each do |expression|
        output << template.byteslice(cursor, [expression.template_start - cursor, 0].max).to_s
        escaped = expression.full_text(template).gsub("&", "&amp;").gsub('"', "&quot;").gsub("'", "&#39;").gsub("<", "&lt;").gsub(">", "&gt;")
        output << escaped
        cursor = expression.template_end
      end
      output << template.byteslice(cursor, [template.bytesize - cursor, 0].max).to_s
      output
    end

    sig { params(text: String).returns(String) }
    def self.escape_literal_braces(text)
      return text unless text.include?("{{") || text.include?("}}")
      if RUBY_ENGINE == "spinel"
        return GooseHtmlBridge.mochi_goose_tpl_escape_literal_braces(text, text.bytesize)
      end
      output = +""
      index = 0
      while index < text.bytesize
        pair = text.byteslice(index, 2)
        if pair == "{{" || pair == "}}"
          output << (pair == "{{" ? "\uE000" : "\uE001")
          index += 2
        elsif text.getbyte(index) == 123 && (close = matching_brace(text, index))
          output << text.byteslice(index, close - index + 1).to_s
          index = close + 1
        else
          output << text.byteslice(index, 1).to_s
          index += 1
        end
      end
      output
    end

    sig { params(text: String, char_pos: Integer).returns(Integer) }
    def self.after_placeholder(text, char_pos)
      open = char_to_byte(text, char_pos)
      close = matching_brace(text, open)
      close ? byte_to_char(text, close) + 1 : char_pos + 1
    end

    sig { params(text: String, char_index: Integer).returns(Integer) }
    def self.char_to_byte(text, char_index) = text[0, char_index].to_s.bytesize
    sig { params(text: String, byte_index: Integer).returns(Integer) }
    def self.byte_to_char(text, byte_index) = text.byteslice(0, byte_index).to_s.length

    sig { params(text: String, open: Integer, open_byte: Integer, close_byte: Integer).returns(T.nilable(Integer)) }
    def self.matching_delimiter(text, open, open_byte, close_byte)
      return nil unless open < text.bytesize && text.getbyte(open) == open_byte
      depth = 1
      index = open + 1
      while index < text.bytesize
        byte = T.must(text.getbyte(index))
        if [39, 34, 96].include?(byte)
          index = skip_quoted(text, index)
        elsif byte == 37 && (finish = percent_literal_end(text, index))
          index = finish
        elsif byte == 35
          index = (text.b.index("\n", index) || text.bytesize)
        elsif byte == open_byte
          depth += 1
          index += 1
        elsif byte == close_byte
          depth -= 1
          return index if depth.zero?
          index += 1
        else
          index += 1
        end
      end
      nil
    end

    sig { params(byte: Integer).returns(T::Boolean) }
    def self.whitespace?(byte) = [9, 10, 13, 32].include?(byte)

    sig { params(text: String, open: Integer).returns(Integer) }
    def self.skip_quoted(text, open)
      quote = T.must(text.getbyte(open))
      index = open + 1
      escaped = T.let(false, T::Boolean)
      while index < text.bytesize
        byte = T.must(text.getbyte(index))
        if escaped
          escaped = false
        elsif byte == 92
          escaped = true
        elsif quote != 39 && byte == 35 && text.getbyte(index + 1) == 123
          close = matching_brace(text, index + 1)
          return text.bytesize unless close
          index = close
        elsif byte == quote
          return index + 1
        end
        index += 1
      end
      text.bytesize
    end

    sig { params(text: String, index: Integer).returns(T.nilable(Integer)) }
    def self.percent_literal_end(text, index)
      kind = text.getbyte(index + 1)
      return nil unless kind && "QqWwIiRrSsXx".bytes.include?(kind)
      delimiter = text.getbyte(index + 2)
      return nil unless delimiter
      closing = { 123 => 125, 91 => 93, 40 => 41, 60 => 62 }.fetch(delimiter, delimiter)
      cursor = index + 3
      depth = 1
      interpolate = "QWIrxX".bytes.include?(kind)
      while cursor < text.bytesize
        byte = T.must(text.getbyte(cursor))
        if byte == 92
          cursor += 2
          next
        elsif interpolate && byte == 35 && text.getbyte(cursor + 1) == 123
          close = matching_brace(text, cursor + 1)
          return text.bytesize unless close
          cursor = close + 1
          next
        elsif byte == closing
          depth -= 1
          return cursor + 1 if depth.zero?
        elsif delimiter != closing && byte == delimiter
          depth += 1
        end
        cursor += 1
      end
      text.bytesize
    end

    private
    sig { params(node: T.untyped, expression: TemplateExpression).void }
    def validate_node(node, expression)
      if REJECTED_NODE_TYPES.include?(node.type)
        raise TemplateExpressionError.new("unsupported #{node.type.tr("_", " ")} in template expression #{expression.source.inspect}; move it into a helper method", expression.span)
      end
      if node.type == "call"
        receiver = node.child_by_field_name("receiver")
        method = node.child_by_field_name("method")
        if receiver && method && receiver.text == "Mochi" && method.text == "raw" && self.class.trusted_markup_source(expression.source).nil?
          raise TemplateExpressionError.new("Mochi.raw must wrap the entire template expression, got #{expression.source.inspect}", expression.span)
        end
      end
      node.each_named_child { |child| validate_node(child, expression) }
    end

    sig { params(text: String, needle: Integer).returns(T.nilable(Integer)) }
    def find_unquoted(text, needle)
      index = 0
      while index < text.bytesize
        byte = T.must(text.getbyte(index))
        if [39, 34, 96].include?(byte)
          index = self.class.skip_quoted(text, index)
        elsif byte == 37 && (finish = self.class.percent_literal_end(text, index))
          index = finish
        else
          return index if byte == needle
          index += 1
        end
      end
      nil
    end
  end
end
