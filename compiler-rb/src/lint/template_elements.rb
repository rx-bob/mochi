# typed: strict

require "set"
require "sorbet-runtime"
require_relative "../html/template_expression"

module Mochi
  module Lint
    module TemplateElements
      extend T::Sig
      class Attribute
        extend T::Sig
        sig { returns(String) }; attr_reader :name
        sig { returns(Integer) }; attr_reader :start, :finish, :name_start, :name_end, :value_start, :value_end
        sig { returns(T::Boolean) }; attr_reader :bare
        sig { params(name: String, start: Integer, finish: Integer, name_start: Integer, name_end: Integer, value_start: Integer, value_end: Integer, bare: T::Boolean).void }
        def initialize(name, start, finish, name_start, name_end, value_start, value_end, bare)
          @name = T.let(name, String)
          @start = T.let(start, Integer)
          @finish = T.let(finish, Integer)
          @name_start = T.let(name_start, Integer)
          @name_end = T.let(name_end, Integer)
          @value_start = T.let(value_start, Integer)
          @value_end = T.let(value_end, Integer)
          @bare = T.let(bare, T::Boolean)
        end
      end

      class TextSegment
        extend T::Sig
        sig { returns(Integer) }; attr_reader :start, :finish
        sig { params(start: Integer, finish: Integer).void }
        def initialize(start, finish)
          @start = T.let(start, Integer)
          @finish = T.let(finish, Integer)
        end
      end

      class Element
        extend T::Sig
        sig { returns(String) }; attr_reader :tag
        sig { returns(Integer) }; attr_reader :start, :name_start, :name_end, :finish
        sig { returns(T::Array[Attribute]) }; attr_reader :attributes
        sig { returns(T::Boolean) }; attr_reader :dynamic_attributes, :dynamic_content
        sig { returns(T::Array[Element]) }; attr_reader :children
        sig { returns(T::Array[TextSegment]) }; attr_reader :text_segments
        sig { returns(T.nilable(Element)) }; attr_accessor :parent
        sig { returns(T.nilable(Integer)) }; attr_accessor :close_start, :end_byte
        sig { params(tag: String, start: Integer, name_start: Integer, name_end: Integer, finish: Integer, attributes: T::Array[Attribute], dynamic_attributes: T::Boolean).void }
        def initialize(tag, start, name_start, name_end, finish, attributes, dynamic_attributes)
          @tag = T.let(tag, String)
          @start = T.let(start, Integer)
          @name_start = T.let(name_start, Integer)
          @name_end = T.let(name_end, Integer)
          @finish = T.let(finish, Integer)
          @attributes = T.let(attributes, T::Array[Attribute])
          @dynamic_attributes = T.let(dynamic_attributes, T::Boolean)
          @dynamic_content = T.let(false, T::Boolean)
          @children = T.let([], T::Array[Element])
          @text_segments = T.let([], T::Array[TextSegment])
          @parent = T.let(nil, T.nilable(Element))
          @close_start = T.let(nil, T.nilable(Integer))
          @end_byte = T.let(nil, T.nilable(Integer))
        end
        sig { params(value: T::Boolean).void }
        def dynamic_content=(value)
          @dynamic_content = value
        end
        sig { params(name: String).returns(T.nilable(Attribute)) }; def attribute(name) = @attributes.find { |item| item.name.downcase == name }
        sig { returns(T::Boolean) }
        def dynamic_attributes? = @dynamic_attributes
      end

      class Document
        extend T::Sig
        sig { returns(T::Array[Element]) }; attr_reader :roots, :elements
        sig { params(roots: T::Array[Element], elements: T::Array[Element]).void }
        def initialize(roots, elements)
          @roots = T.let(roots, T::Array[Element])
          @elements = T.let(elements, T::Array[Element])
        end
      end

      VOID_ELEMENTS = T.let(Set.new(%w[area base br col embed hr img input link meta param source track wbr]).freeze, T::Set[String])

      sig { params(text: String, parser: TemplateExpressionParser).returns(Document) }
      def self.scan(text, parser = TemplateExpressionParser.new)
        Scanner.new(text, parser).scan
      end

      class Scanner
        extend T::Sig
        sig { params(text: String, parser: TemplateExpressionParser).void }
        def initialize(text, parser)
          @text = T.let(text, String)
          @parser = T.let(parser, TemplateExpressionParser)
          @roots = T.let([], T::Array[Element])
          @elements = T.let([], T::Array[Element])
          @stack = T.let([], T::Array[Element])
          @index = T.let(0, Integer)
          @text_start = T.let(-1, Integer)
        end

        sig { returns(Document) }
        def scan
          while @index < @text.bytesize
            case @text.getbyte(@index)
            when 60 then scan_angle
            when 123 then scan_open_brace
            when 125 then scan_close_brace
            else start_text; @index += 1
            end
          end
          flush_text(@text.bytesize)
          close_unclosed
          Document.new(@roots, @elements)
        end

        private
        sig { void }
        def scan_angle
          flush_text(@index)
          if @text.byteslice(@index, 4) == "<!--"
            ending = @text.b.index("-->", @index + 4)
            @index = ending ? ending + 3 : @text.bytesize
            return
          end
          if @index + 1 >= @text.bytesize
            start_text; @index += 1; return
          end
          case @text.getbyte(@index + 1)
          when 47 then scan_end_tag
          when 33, 63 then @index = skip_tag(@index + 2)
          else
            letter?(@text.getbyte(@index + 1)) ? scan_start_tag : (start_text; @index += 1)
          end
        end

        sig { void }
        def scan_open_brace
          if @text.getbyte(@index + 1) == 123
            start_text; @index += 2; return
          end
          flush_text(@index)
          close = TemplateExpressionParser.matching_brace(@text, @index)
          unless close
            @stack.last&.dynamic_content = true
            @index += 1
            return
          end
          inner_start = @index + 1
          inner_end = close
          inner_start += 1 while inner_start < inner_end && whitespace?(@text.getbyte(inner_start))
          inner_end -= 1 while inner_end > inner_start && whitespace?(@text.getbyte(inner_end - 1))
          source = @text.byteslice(inner_start, [inner_end - inner_start, 0].max).to_s
          @stack.last&.dynamic_content = true unless structural?(source)
          @index = close + 1
        end

        sig { void }
        def scan_close_brace
          start_text
          @index += @text.getbyte(@index + 1) == 125 ? 2 : 1
        end

        sig { void }
        def scan_start_tag
          start = @index
          index = start + 1
          name_start = index
          index += 1 while index < @text.bytesize && name_byte?(@text.getbyte(index))
          name_end = index
          tag = @text.byteslice(name_start, [name_end - name_start, 0].max).to_s.downcase
          if tag.empty?
            start_text; @index += 1; return
          end
          attrs = T.let([], T::Array[Attribute])
          dynamic = T.let(false, T::Boolean)
          self_closing = T.let(false, T::Boolean)
          finish = @text.bytesize
          while index < @text.bytesize
            index = skip_whitespace(index)
            break if index >= @text.bytesize
            byte = T.must(@text.getbyte(index))
            if byte == 62
              finish = index + 1; index = finish; break
            elsif byte == 47 && @text.getbyte(index + 1) == 62
              self_closing = true; finish = index + 2; index = finish; break
            elsif byte == 123
              dynamic = true; index = skip_placeholder(index); next
            elsif !name_byte?(byte)
              index += 1; next
            end
            attr_start = index
            index += 1 while index < @text.bytesize && name_byte?(@text.getbyte(index))
            name_end_attr = index
            name = @text.byteslice(attr_start, [name_end_attr - attr_start, 0].max).to_s
            index = skip_whitespace(index)
            value_start = index
            value_end = index
            bare = T.let(true, T::Boolean)
            if @text.getbyte(index) == 61
              bare = false
              index = skip_whitespace(index + 1)
              quote = @text.getbyte(index)
              if quote == 34 || quote == 39
                index += 1; value_start = index
                closed = T.let(false, T::Boolean)
                while index < @text.bytesize
                  current = T.must(@text.getbyte(index))
                  if current == quote
                    value_end = index; index += 1; closed = true; break
                  elsif current == 123
                    if close = TemplateExpressionParser.matching_brace(@text, index)
                      dynamic = true if hash_spread?(index, close, true)
                      index = close + 1
                    else
                      index += 1
                    end
                  else index += 1
                  end
                end
                value_end = index unless closed
              else
                value_start = index
                while index < @text.bytesize
                  current = T.must(@text.getbyte(index))
                  break if whitespace?(current) || current == 62 || (current == 47 && @text.getbyte(index + 1) == 62)
                  if current == 123
                    if close = TemplateExpressionParser.matching_brace(@text, index)
                      dynamic = true if hash_spread?(index, close, false)
                      index = close + 1
                    else index += 1
                    end
                  else index += 1
                  end
                end
                value_end = index
              end
            end
            attrs << Attribute.new(name, attr_start, index, attr_start, name_end_attr, value_start, value_end, bare)
          end
          element = Element.new(tag, start, name_start, name_end, finish, attrs, dynamic)
          if parent = @stack.last
            element.parent = parent
            parent.children << element
          else
            @roots << element
          end
          @elements << element
          if self_closing || VOID_ELEMENTS.include?(tag)
            element.close_start = finish; element.end_byte = finish
          else
            @stack << element
          end
          @index = index
        end

        sig { void }
        def scan_end_tag
          start = @index
          index = skip_whitespace(start + 2)
          name_start = index
          index += 1 while index < @text.bytesize && name_byte?(@text.getbyte(index))
          tag = @text.byteslice(name_start, [index - name_start, 0].max).to_s.downcase
          close = @text.b.index(">", index)
          next_index = close ? close + 1 : @text.bytesize
          close_element(tag, start, next_index) unless tag.empty?
          @index = next_index
        end

        sig { params(tag: String, close_start: Integer, next_index: Integer).void }
        def close_element(tag, close_start, next_index)
          match = @stack.rindex { |element| element.tag == tag }
          return unless match
          while @stack.length > match
            element = T.must(@stack.pop)
            element.close_start ||= close_start
            element.end_byte ||= next_index
          end
        end

        sig { void }
        def close_unclosed
          while (element = @stack.pop)
            element.end_byte ||= @text.bytesize
          end
        end

        sig { void }
        def start_text
          @text_start = @index if @text_start < 0
        end

        sig { params(limit: Integer).void }
        def flush_text(limit)
          if @text_start >= 0 && limit > @text_start && (parent = @stack.last)
            parent.text_segments << TextSegment.new(@text_start, limit)
          end
          @text_start = -1
        end

        sig { params(index: Integer, close: Integer, quoted: T::Boolean).returns(T::Boolean) }
        def hash_spread?(index, close, quoted)
          return false unless @text.getbyte(index + 1) == 123
          return true unless quoted
          token = @text.byteslice(index, [close + 1 - index, 0].max).to_s
          @parser.hash_literal_intent?(token[1...-1].to_s)
        end

        sig { params(index: Integer).returns(Integer) }
        def skip_placeholder(index)
          close = TemplateExpressionParser.matching_brace(@text, index)
          close ? close + 1 : index + 1
        end

        sig { params(index: Integer).returns(Integer) }
        def skip_tag(index)
          while index < @text.bytesize
            return index + 1 if @text.getbyte(index) == 62
            index += 1
          end
          index
        end

        sig { params(index: Integer).returns(Integer) }
        def skip_whitespace(index)
          index += 1 while index < @text.bytesize && whitespace?(@text.getbyte(index))
          index
        end

        sig { params(source: String).returns(T::Boolean) }
        def structural?(source)
          value = source.strip
          %w[else end].include?(value) || %w[each if elsif unless with].any? { |prefix| value.start_with?("#{prefix} ") }
        end

        sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
        def letter?(byte) = !!(byte && ((65..90).cover?(byte) || (97..122).cover?(byte)))
        sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
        def name_byte?(byte) = !!(byte && (letter?(byte) || (48..57).cover?(byte) || [95, 45, 58, 46].include?(byte)))
        sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
        def whitespace?(byte) = byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 12
      end
    end
  end
end
