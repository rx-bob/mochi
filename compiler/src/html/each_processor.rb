# typed: true

require "sorbet-runtime"
require_relative "template_expression"

module Mochi
  class EachResult
    extend T::Sig
    attr_reader :html, :each_blocks
    sig { params(html: String, each_blocks: T::Array[EachBlock]).void }
    def initialize(html:, each_blocks:); @html, @each_blocks = html, each_blocks; end
  end

  class EachLoopDef
    extend T::Sig
    attr_reader :array_name, :item_name, :index_name, :key_expression
    sig { params(array_name: String, item_name: String, index_name: T.nilable(String), key_expression: T.nilable(String)).void }
    def initialize(array_name:, item_name:, index_name: nil, key_expression: nil)
      @array_name, @item_name, @index_name, @key_expression = array_name, item_name, index_name, key_expression
    end
  end

  class EachBlock
    extend T::Sig
    attr_reader :loop_def, :content, :start_pos, :end_pos, :content_start_pos, :id, :children
    sig { params(loop_def: EachLoopDef, content: String, start_pos: Integer, end_pos: Integer, content_start_pos: Integer, id: Integer).void }
    def initialize(loop_def:, content:, start_pos:, end_pos:, content_start_pos:, id: 0)
      @loop_def, @content = loop_def, content
      @start_pos, @end_pos, @content_start_pos, @id = start_pos, end_pos, content_start_pos, id
      @children = T.let([], T::Array[EachBlock])
    end
    sig { params(other: EachBlock).returns(T::Boolean) }
    def contains?(other) = !!(other.start_pos > @start_pos && other.end_pos < @end_pos)
  end

  class EachMatch
    extend T::Sig
    attr_reader :loop_def, :content_start
    sig { params(loop_def: EachLoopDef, content_start: Integer).void }
    def initialize(loop_def:, content_start:); @loop_def, @content_start = loop_def, content_start; end
  end

  class EachProcessor
    extend T::Sig
    EACH_TOKEN = "{each "
    END_TOKEN = "{end}"

    sig { params(html: String, pos: Integer).returns(T.nilable(EachMatch)) }
    def self.try_match_each_token(html, pos)
      return nil unless html[pos..].to_s.start_with?(EACH_TOKEN)
      open_byte = TemplateExpressionParser.char_to_byte(html, pos)
      close_byte = TemplateExpressionParser.matching_brace(html, open_byte)
      return nil unless close_byte
      close_char = TemplateExpressionParser.byte_to_char(html, close_byte)
      loop_def = extract_loop_definition(html[(pos + EACH_TOKEN.length)...close_char].to_s.strip)
      loop_def && EachMatch.new(loop_def: loop_def, content_start: close_char + 1)
    end

    sig { params(html: String, id_start: Integer).returns(EachResult) }
    def self.process(html, id_start = 0)
      return EachResult.new(html: html, each_blocks: []) unless html.include?(EACH_TOKEN)
      blocks = extract_each_blocks(html, id_start)
      result = html.dup
      roots(blocks).sort_by(&:start_pos).reverse_each do |block|
        result = replace_range(result, block.start_pos, block.end_pos, "<!--each-anchor-#{block.id}-->")
      end
      EachResult.new(html: result, each_blocks: blocks)
    end

    sig { params(html: String, id_start: Integer).returns(T::Array[EachBlock]) }
    def self.extract_each_blocks(html, id_start = 0)
      result = T.let([], T::Array[EachBlock])
      stack = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      block_stack = T.let([], T::Array[T::Boolean])
      next_id = id_start
      html_b = html.b
      ascii = html.ascii_only?
      byte_pos = 0
      char_pos = 0
      html_bytes = html.bytesize
      while byte_pos < html_bytes
        brace = html_b.index("{", byte_pos)
        break unless brace
        char_pos = ascii ? brace : char_pos + html.byteslice(byte_pos, brace - byte_pos).to_s.length
        byte_pos = brace
        prefix = html.byteslice(byte_pos, 8).to_s
        if prefix.start_with?(EACH_TOKEN)
          ending = TemplateExpressionParser.matching_brace(html, byte_pos)
          break unless ending
          content_start_byte = ending + 1
          content_start_char = ascii ? content_start_byte : char_pos + html.byteslice(byte_pos, content_start_byte - byte_pos).to_s.length
          loop_def = extract_loop_definition(html.byteslice(byte_pos + EACH_TOKEN.bytesize, [ending - (byte_pos + EACH_TOKEN.bytesize), 0].max).to_s.strip)
          if loop_def
            stack << {loop_def: loop_def, start_pos: char_pos, content_start: content_start_char, content_start_byte: content_start_byte, id: next_id}
            block_stack << true
            next_id += 1
          end
          byte_pos = content_start_byte
          char_pos = content_start_char
        elsif control_token?(prefix)
          block_stack << false
          ending = TemplateExpressionParser.matching_brace(html, byte_pos)
          next_byte = ending ? ending + 1 : byte_pos + 1
          char_pos = ascii ? next_byte : char_pos + html.byteslice(byte_pos, next_byte - byte_pos).to_s.length
          byte_pos = next_byte
        elsif prefix.start_with?(END_TOKEN)
          unless block_stack.empty?
            closes_each = block_stack.pop
            if closes_each && !stack.empty?
              frame = T.must(stack.pop)
              cs_byte = T.cast(frame[:content_start_byte], Integer)
              result << EachBlock.new(
                loop_def: T.cast(frame[:loop_def], EachLoopDef),
                content: html.byteslice(cs_byte, [byte_pos - cs_byte, 0].max).to_s,
                start_pos: T.cast(frame[:start_pos], Integer),
                end_pos: char_pos + END_TOKEN.length,
                content_start_pos: T.cast(frame[:content_start], Integer),
                id: T.cast(frame[:id], Integer)
              )
            end
          end
          byte_pos += END_TOKEN.bytesize
          char_pos += END_TOKEN.length
        else
          ending = TemplateExpressionParser.matching_brace(html, byte_pos)
          next_byte = ending ? ending + 1 : byte_pos + 1
          char_pos = ascii ? next_byte : char_pos + html.byteslice(byte_pos, next_byte - byte_pos).to_s.length
          byte_pos = next_byte
        end
      end
      link_nested_blocks(result)
      result
    end

    sig { params(loop_str: String).returns(T.nilable(EachLoopDef)) }
    def self.extract_loop_definition(loop_str)
      parts = loop_str.split(" as ")
      return nil unless parts.length == 2
      array_name = T.must(parts[0]).strip
      return nil if array_name.empty?
      declarations = TemplateExpressionParser.split_arguments(T.must(parts[1]))
      return nil if declarations.empty?
      item_name = declarations.shift
      return nil if item_name.nil? || item_name.empty?
      index_name = T.let(nil, T.nilable(String))
      key_expression = T.let(nil, T.nilable(String))
      declarations.each do |declaration|
        if (match = /\Akey\s*:\s*(.*)\z/m.match(declaration))
          expression = T.must(match[1]).strip
          raise TemplateExpressionError, "each key: requires a Ruby expression" if expression.empty?
          raise TemplateExpressionError, "each accepts only one key: expression" if key_expression
          key_expression = expression
        else
          raise TemplateExpressionError, "each loop accepts one item name, one index name, and one key: expression" if index_name
          index_name = declaration
        end
      end
      EachLoopDef.new(array_name: array_name, item_name: item_name, index_name: index_name, key_expression: key_expression)
    end

    sig { params(blocks: T::Array[EachBlock]).void }
    def self.link_nested_blocks(blocks)
      blocks.each { |block| block.children.clear }
      blocks.each do |block|
        parent = blocks.select { |candidate| !candidate.equal?(block) && candidate.contains?(block) }.max_by(&:start_pos)
        parent.children << block if parent
      end
      blocks.each { |block| block.children.sort_by!(&:start_pos) }
    end

    sig { params(blocks: T::Array[EachBlock]).returns(T::Array[EachBlock]) }
    def self.roots(blocks)
      blocks.select { |block| blocks.none? { |candidate| !candidate.equal?(block) && candidate.contains?(block) } }.sort_by(&:start_pos)
    end

    sig { params(str: String, start_pos: Integer, end_pos: Integer, replacement: String).returns(String) }
    def self.replace_range(str, start_pos, end_pos, replacement)
      str[0...start_pos].to_s + replacement + str[end_pos..].to_s
    end

    sig { params(tail: String).returns(T::Boolean) }
    def self.control_token?(tail)
      ["{if ", "{unless ", "{with ", "{with}"].any? { |token| tail.start_with?(token) }
    end
    private_class_method :control_token?
  end
end
