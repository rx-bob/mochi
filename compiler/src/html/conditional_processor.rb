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
    Frame = Struct.new(:condition, :start, :content_start, :id, :branches, :children)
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
      pos = 0
      while pos < html.length
        brace = html.index("{", pos)
        break unless brace
        pos = brace
        byte_pos = char_to_byte(html, pos)
        if html[pos..].to_s.start_with?("{if ") || html[pos..].to_s.start_with?("{unless ")
          ending_byte = TemplateAttributes.placeholder_end(html, byte_pos)
          ending = byte_to_char(html, ending_byte)
          token_size = html[pos..].to_s.start_with?("{unless ") ? 8 : 4
          condition = html.byteslice(byte_pos + token_size, [ending_byte - 1 - (byte_pos + token_size), 0].max).to_s.strip
          stack << Frame.new(condition, pos, ending, next_id, [], [])
          next_id += 1
          pos = ending
        elsif html[pos..].to_s.start_with?("{elsif ") && !stack.empty?
          ending_byte = TemplateAttributes.placeholder_end(html, byte_pos)
          ending = byte_to_char(html, ending_byte)
          frame = T.must(stack.last)
          finish_branch(frame, html, pos)
          frame.condition = html.byteslice(byte_pos + 7, [ending_byte - 1 - (byte_pos + 7), 0].max).to_s.strip
          frame.content_start = ending
          frame.children = []
          pos = ending
        elsif html[pos..].to_s.start_with?("{else}") && !stack.empty?
          frame = T.must(stack.last)
          finish_branch(frame, html, pos)
          frame.condition = nil
          frame.content_start = pos + 6
          frame.children = []
          pos += 6
        elsif html[pos..].to_s.start_with?("{end}") && !stack.empty?
          frame = T.must(stack.pop)
          finish_branch(frame, html, pos)
          block = ConditionalBlock.new(branches: frame.branches, start_pos: frame.start, end_pos: pos + 5, content_start_pos: frame.branches.first&.start_pos || frame.content_start, id: frame.id)
          all_blocks << block
          pos += 5
          T.must(stack.last).children << block unless stack.empty?
        elsif html[pos..].to_s.start_with?("{each ")
          pos = skip_each(html, pos)
        else
          pos = byte_to_char(html, TemplateAttributes.placeholder_end(html, byte_pos)) rescue pos + 1
        end
      end
      all_blocks
    end

    sig { params(frame: T.untyped, html: String, ending: Integer).void }
    def self.finish_branch(frame, html, ending)
      content = html[frame.content_start...ending].to_s
      frame.branches << ConditionalBranch.new(condition: frame.condition, content: content, start_pos: frame.content_start, end_pos: ending, children: frame.children)
    end
    private_class_method :finish_branch

    sig { params(html: String, start: Integer).returns(Integer) }
    def self.skip_each(html, start)
      depth = 1
      pos = byte_to_char(html, TemplateAttributes.placeholder_end(html, char_to_byte(html, start)))
      while pos < html.length
        brace = html.index("{", pos)
        return html.length unless brace
        token = html[brace..].to_s
        if token.start_with?("{each ") || token.start_with?("{if ") || token.start_with?("{unless ")
          depth += 1
          pos = byte_to_char(html, TemplateAttributes.placeholder_end(html, char_to_byte(html, brace)))
        elsif token.start_with?("{end}")
          depth -= 1
          return brace + 5 if depth.zero?
          pos = brace + 5
        else
          pos = byte_to_char(html, TemplateAttributes.placeholder_end(html, char_to_byte(html, brace))) rescue brace + 1
        end
      end
      html.length
    end
    private_class_method :skip_each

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
