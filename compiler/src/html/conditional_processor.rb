# typed: true

require "sorbet-runtime"
require_relative "template_attributes"

module Mochi
  class ConditionalBranch
    extend T::Sig
    attr_accessor :condition, :content, :start_pos, :end_pos, :children
    sig { params(condition: T.nilable(String), content: String, start_pos: Integer, end_pos: Integer, children: T::Array[T.untyped]).void }
    def initialize(condition:, content:, start_pos:, end_pos:, children: [])
      @condition, @content, @start_pos, @end_pos, @children = condition, content, start_pos, end_pos, children
    end
  end

  class ConditionalBlock
    extend T::Sig
    attr_accessor :branches, :start_pos, :end_pos, :content_start_pos, :id
    sig { params(branches: T::Array[ConditionalBranch], start_pos: Integer, end_pos: Integer, content_start_pos: Integer, id: Integer).void }
    def initialize(branches:, start_pos:, end_pos:, content_start_pos:, id:)
      @branches, @start_pos, @end_pos, @content_start_pos, @id = branches, start_pos, end_pos, content_start_pos, id
    end
    sig { returns(T.nilable(String)) }
    def condition = @branches.first&.condition
    sig { returns(String) }
    def content = @branches.first&.content || ""
    sig { params(other: ConditionalBlock).returns(T::Boolean) }
    def contains?(other) = !!(other.start_pos > @start_pos && other.end_pos < @end_pos)
  end

  class ConditionalResult
    extend T::Sig
    attr_reader :html, :conditionals
    sig { params(html: String, conditionals: T::Array[ConditionalBlock]).void }
    def initialize(html:, conditionals:); @html, @conditionals = html, conditionals; end
  end

  class ConditionalProcessor
    extend T::Sig
    TOKENS = T.let({ if: "{if ", elsif: "{elsif ", else: "{else}", end: "{end}", each: "{each " }.freeze, T::Hash[Symbol, String])
    Frame = Struct.new(:condition, :start, :content_start, :content_start_byte, :id, :branches, :children)
    sig { params(html: String).returns(ConditionalResult) }
    def self.process(html)
      return ConditionalResult.new(html: html, conditionals: []) unless html.include?(T.must(TOKENS[:if]))
      blocks = extract_conditionals(html)
      roots = blocks.reject { |block| blocks.any? { |other| !other.equal?(block) && other.contains?(block) } }
      result = html.dup
      roots.sort_by(&:start_pos).reverse_each do |block|
        result = result[0...block.start_pos].to_s + "<!--if-anchor-#{block.id}-->" + result[block.end_pos..].to_s
      end
      ConditionalResult.new(html: result, conditionals: blocks)
    end

    sig { params(html: String).returns(T::Array[ConditionalBlock]) }
    def self.extract_conditionals(html)
      all_blocks = T.let([], T::Array[ConditionalBlock])
      return all_blocks unless html.include?(T.must(TOKENS[:if]))
      stack = T.let([], T::Array[T.untyped])
      next_id = 0
      html_b = html.b
      ascii = html.ascii_only?
      html_bytes = html.bytesize
      byte_pos = 0
      char_pos = 0
      while byte_pos < html_bytes
        brace = html_b.index("{", byte_pos)
        break unless brace
        char_pos = ascii ? brace : char_pos + html.byteslice(byte_pos, brace - byte_pos).to_s.length
        byte_pos = brace
        prefix = html.byteslice(byte_pos, 8).to_s
        if prefix.start_with?("{if ") || prefix.start_with?("{unless ")
          ending_byte = TemplateAttributes.placeholder_end(html, byte_pos)
          ending_char = ascii ? ending_byte : char_pos + html.byteslice(byte_pos, ending_byte - byte_pos).to_s.length
          token_size = prefix.start_with?("{unless ") ? 8 : 4
          condition = html.byteslice(byte_pos + token_size, [ending_byte - 1 - (byte_pos + token_size), 0].max).to_s.strip
          stack << Frame.new(condition, char_pos, ending_char, ending_byte, next_id, [], [])
          next_id += 1
          byte_pos = ending_byte
          char_pos = ending_char
        elsif prefix.start_with?("{elsif ") && !stack.empty?
          ending_byte = TemplateAttributes.placeholder_end(html, byte_pos)
          ending_char = ascii ? ending_byte : char_pos + html.byteslice(byte_pos, ending_byte - byte_pos).to_s.length
          frame = T.must(stack.last)
          finish_branch(frame, html, char_pos, byte_pos)
          frame.condition = html.byteslice(byte_pos + 7, [ending_byte - 1 - (byte_pos + 7), 0].max).to_s.strip
          frame.content_start = ending_char
          frame.content_start_byte = ending_byte
          frame.children = []
          byte_pos = ending_byte
          char_pos = ending_char
        elsif prefix.start_with?("{else}") && !stack.empty?
          frame = T.must(stack.last)
          finish_branch(frame, html, char_pos, byte_pos)
          frame.condition = nil
          frame.content_start = char_pos + 6
          frame.content_start_byte = byte_pos + 6
          frame.children = []
          byte_pos += 6
          char_pos += 6
        elsif prefix.start_with?("{end}") && !stack.empty?
          frame = T.must(stack.pop)
          finish_branch(frame, html, char_pos, byte_pos)
          block = ConditionalBlock.new(branches: frame.branches, start_pos: frame.start, end_pos: char_pos + 5, content_start_pos: frame.branches.first&.start_pos || frame.content_start, id: frame.id)
          all_blocks << block
          byte_pos += 5
          char_pos += 5
          T.must(stack.last).children << block unless stack.empty?
        elsif prefix.start_with?("{each ")
          next_byte = skip_each_bytes(html, html_b, byte_pos)
          char_pos = ascii ? next_byte : char_pos + html.byteslice(byte_pos, next_byte - byte_pos).to_s.length
          byte_pos = next_byte
        else
          next_byte = TemplateAttributes.placeholder_end(html, byte_pos) rescue byte_pos + 1
          char_pos = ascii ? next_byte : char_pos + html.byteslice(byte_pos, next_byte - byte_pos).to_s.length
          byte_pos = next_byte
        end
      end
      all_blocks
    end

    sig { params(frame: T.untyped, html: String, ending_char: Integer, ending_byte: Integer).void }
    def self.finish_branch(frame, html, ending_char, ending_byte)
      content = html.byteslice(frame.content_start_byte, [ending_byte - frame.content_start_byte, 0].max).to_s
      frame.branches << ConditionalBranch.new(condition: frame.condition, content: content, start_pos: frame.content_start, end_pos: ending_char, children: frame.children)
    end
    private_class_method :finish_branch

    sig { params(html: String, html_b: String, start_byte: Integer).returns(Integer) }
    def self.skip_each_bytes(html, html_b, start_byte)
      depth = 1
      byte_pos = TemplateAttributes.placeholder_end(html, start_byte)
      html_bytes = html.bytesize
      while byte_pos < html_bytes
        brace = html_b.index("{", byte_pos)
        return html_bytes unless brace
        prefix = html.byteslice(brace, 8).to_s
        if prefix.start_with?("{each ") || prefix.start_with?("{if ") || prefix.start_with?("{unless ")
          depth += 1
          byte_pos = TemplateAttributes.placeholder_end(html, brace)
        elsif prefix.start_with?("{end}")
          depth -= 1
          return brace + 5 if depth.zero?
          byte_pos = brace + 5
        else
          byte_pos = TemplateAttributes.placeholder_end(html, brace) rescue brace + 1
        end
      end
      html_bytes
    end
    private_class_method :skip_each_bytes

    sig { params(html: String, char_pos: Integer).returns(Integer) }
    def self.char_to_byte(html, char_pos)
      html[0...char_pos].to_s.bytesize
    end
    private_class_method :char_to_byte

    sig { params(html: String, byte_pos: Integer).returns(Integer) }
    def self.byte_to_char(html, byte_pos)
      html.byteslice(0, [byte_pos, 0].max).to_s.length
    end
    private_class_method :byte_to_char
  end
end
