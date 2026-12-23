# typed: strict

require "sorbet-runtime"
require_relative "goose_html"

module Mochi
  # Minimal, pure-Ruby, case-preserving HTML/SVG DOM parser and serializer
  # using a single-pass byte scanner (no backtracking regexes) suitable for
  # CRuby and Spinel AOT compilation.
  module HtmlDom
    extend T::Sig

    VOID_ELEMENTS = T.let({
      "area" => true,
      "base" => true,
      "br" => true,
      "col" => true,
      "embed" => true,
      "hr" => true,
      "img" => true,
      "input" => true,
      "link" => true,
      "meta" => true,
      "param" => true,
      "source" => true,
      "track" => true,
      "wbr" => true
    }.freeze, T::Hash[String, T::Boolean])

    RAW_TEXT_ELEMENTS = T.let({
      "script" => true,
      "style" => true
    }.freeze, T::Hash[String, T::Boolean])

    NAMED_ENTITIES = T.let({
      "amp" => "&",
      "lt" => "<",
      "gt" => ">",
      "quot" => "\"",
      "apos" => "'",
      "nbsp" => "\u00A0"
    }.freeze, T::Hash[String, String])

    # Represents a single HTML/SVG element attribute with its original name
    # (case-preserved in SVG namespace) and decoded string value.
    class Attribute
      extend T::Sig

      sig { returns(String) }
      attr_reader :name

      sig { returns(String) }
      attr_accessor :value

      sig { params(name: String, value: String, boolean: T::Boolean).void }
      def initialize(name, value, boolean: false)
        @name = T.let(name, String)
        @value = T.let(value, String)
        @boolean = T.let(boolean, T::Boolean)
      end

      sig { returns(T::Boolean) }
      def boolean?
        @boolean
      end
    end

    # Represents a document, element, text, or comment node in the HTML/SVG tree.
    class Node
      extend T::Sig

      sig { returns(String) }
      attr_reader :name

      sig { returns(T.nilable(Node)) }
      attr_accessor :parent

      sig { returns(T::Array[Node]) }
      attr_reader :children

      sig { returns(T::Hash[String, Attribute]) }
      attr_reader :attributes

      sig { returns(String) }
      attr_reader :namespace

      sig { params(name: String, namespace: String, content: String, parent: T.nilable(Node)).void }
      def initialize(name:, namespace: "html", content: "", parent: nil)
        @name = T.let(name, String)
        @namespace = T.let(namespace, String)
        @content = T.let(content, String)
        @parent = T.let(parent, T.nilable(Node))
        @children = T.let([], T::Array[Node])
        @attributes = T.let({}, T::Hash[String, Attribute])
      end

      sig { returns(T::Boolean) }
      def text?
        @name == "#text"
      end

      sig { returns(T::Boolean) }
      def comment?
        @name == "#comment"
      end

      sig { returns(T::Boolean) }
      def document?
        @name == "#document"
      end

      sig { returns(T::Boolean) }
      def element?
        !text? && !comment? && !document?
      end

      sig { returns(String) }
      def text
        return @content if text? || comment?
        return +"" if @children.empty?

        out = +""
        @children.each do |child|
          out << child.text unless child.comment?
        end
        out
      end

      sig { params(value: String).returns(String) }
      def content=(value)
        str = value.to_s
        if text? || comment?
          @content = str
        else
          @children.clear
          append_child(Node.new(name: "#text", namespace: @namespace, content: str)) unless str.empty?
        end
        str
      end

      sig { params(attr_name: String).returns(T.nilable(String)) }
      def [](attr_name)
        @attributes[attr_name]&.value
      end

      sig { params(attr_name: String, value: String).returns(String) }
      def []=(attr_name, value)
        str = value.to_s
        @attributes[attr_name] = Attribute.new(attr_name, str, boolean: false)
        str
      end

      sig { params(attr_name: String).returns(T.nilable(Attribute)) }
      def remove_attribute(attr_name)
        @attributes.delete(attr_name)
      end

      sig { params(child: Node).returns(Node) }
      def append_child(child)
        child.parent = self
        @children << child
        child
      end

      sig { returns(String) }
      def inner_html
        return "" if text? || comment?
        return "" if @children.empty?

        out = +""
        @children.each do |child|
          out << child.to_html
        end
        out
      end

      sig { returns(String) }
      def to_html
        return inner_html if document?
        return "<!--#{@content}-->" if comment?
        if text?
          parent = @parent
          if parent && parent.namespace == "html" && RAW_TEXT_ELEMENTS.key?(parent.name.downcase)
            return @content
          end
          return HtmlDom.escape_text(@content)
        end

        out = +"<#{@name}"
        @attributes.each_value do |attr|
          if attr.boolean? && attr.value.empty?
            out << " " << attr.name
          else
            out << " " << attr.name << '="' << HtmlDom.escape_attribute(attr.value) << '"'
          end
        end
        out << ">"
        return out if @namespace == "html" && VOID_ELEMENTS.key?(@name.downcase)

        out << inner_html << "</#{@name}>"
      end

      sig { params(tag: String).returns(T::Array[Node]) }
      def css(tag)
        target = tag.downcase
        matches = T.let([], T::Array[Node])
        collect_by_tag(self, target, matches)
        return [self] if matches.empty? && document? && target == "body"

        matches
      end

      private

      sig { params(node: Node, target: String, matches: T::Array[Node]).void }
      def collect_by_tag(node, target, matches)
        node.children.each do |child|
          matches << child if child.element? && child.name.downcase == target
          collect_by_tag(child, target, matches)
        end
      end
    end

    sig { params(html: String).returns(Node) }
    def self.parse(html)
      source = html.encoding == Encoding::UTF_8 ? html : html.encode(Encoding::UTF_8)
      root = Node.new(name: "#document", namespace: "html")
      stack = T.let([root], T::Array[Node])
      text_buf = +""
      len = source.bytesize
      i = 0

      while i < len
        byte = source.getbyte(i)
        if byte != 60 # '<'
          text_start = i
          i += 1
          while i < len && source.getbyte(i) != 60
            i += 1
          end
          text_buf << source.byteslice(text_start, [i - text_start, 0].max).to_s
          next
        end

        next_byte = source.getbyte(i + 1)
        if next_byte.nil?
          text_buf << "<"
          i += 1
          next
        end

        if next_byte == 33 # '!'
          if source.byteslice(i, 4) == "<!--"
            flush_text(stack, text_buf)
            close_idx = find_comment_end(source, i + 4)
            if close_idx
              comment_text = source.byteslice((i + 4)...close_idx).to_s
              i = close_idx + 3
            else
              comment_text = source.byteslice((i + 4)...len).to_s
              i = len
            end
            parent = T.must(stack.last)
            parent.append_child(Node.new(name: "#comment", namespace: parent.namespace, content: comment_text))
            next
          end

          # Skip declarations like <!DOCTYPE html> or malformed <!...>
          flush_text(stack, text_buf)
          gt = find_byte(source, 62, i + 2)
          i = gt ? gt + 1 : len
          next
        end

        if next_byte == 47 # '/'
          after_slash = source.getbyte(i + 2)
          if ascii_alpha?(after_slash)
            flush_text(stack, text_buf)
            j = i + 2
            while j < len && tag_name_byte?(source.getbyte(j))
              j += 1
            end
            close_name = source.byteslice((i + 2)...j).to_s.downcase
            gt = find_byte(source, 62, j)
            i = gt ? gt + 1 : len
            pop_matching_tag(stack, close_name)
            next
          end

          text_buf << "<"
          i += 1
          next
        end

        unless ascii_alpha?(next_byte)
          text_buf << "<"
          i += 1
          next
        end

        flush_text(stack, text_buf)
        parent = T.must(stack.last)
        j = i + 1
        while j < len && tag_name_byte?(source.getbyte(j))
          j += 1
        end
        raw_tag = source.byteslice((i + 1)...j).to_s
        tag_lower = raw_tag.downcase

        if tag_lower == "svg"
          tag_namespace = "svg"
          child_namespace = "svg"
          elem_name = "svg"
        elsif parent.namespace == "svg"
          tag_namespace = "svg"
          elem_name = raw_tag
          child_namespace = tag_lower == "foreignobject" ? "html" : "svg"
        else
          tag_namespace = "html"
          elem_name = tag_lower
          child_namespace = "html"
        end

        node = Node.new(name: elem_name, namespace: child_namespace)
        j, self_closing = parse_attributes(source, j, node, tag_namespace)
        i = j
        parent.append_child(node)

        is_void = tag_namespace == "html" && VOID_ELEMENTS.key?(tag_lower)
        is_foreign_self_close = tag_namespace == "svg" && self_closing
        if is_void || is_foreign_self_close
          next
        elsif tag_namespace == "html" && RAW_TEXT_ELEMENTS.key?(tag_lower)
          raw_start = i
          close_start, close_end = find_raw_close_tag(source, tag_lower, i)
          raw_body = source.byteslice(raw_start, [close_start - raw_start, 0].max).to_s
          node.append_child(Node.new(name: "#text", namespace: "html", content: raw_body)) unless raw_body.empty?
          i = close_end
        else
          stack << node
        end
      end

      flush_text(stack, text_buf)
      root
    end

    sig { params(str: String).returns(String) }
    def self.escape_text(str)
      return str unless str.include?("&") || str.include?("<") || str.include?(">")
      if RUBY_ENGINE == "spinel"
        return GooseHtmlBridge.mochi_goose_html_escape_text(str, str.bytesize)
      end

      out = +""
      i = 0
      len = str.bytesize
      while i < len
        start = i
        while i < len
          ch = str.getbyte(i)
          break if ch == 38 || ch == 60 || ch == 62
          i += 1
        end
        out << str.byteslice(start, [i - start, 0].max).to_s if i > start
        break if i >= len

        b = str.getbyte(i)
        if b == 38
          out << "&amp;"
        elsif b == 60
          out << "&lt;"
        else
          out << "&gt;"
        end
        i += 1
      end
      out
    end

    sig { params(str: String).returns(String) }
    def self.escape_attribute(str)
      return str unless str.include?("&") || str.include?("<") || str.include?(">") || str.include?('"')
      if RUBY_ENGINE == "spinel"
        return GooseHtmlBridge.mochi_goose_html_escape_attribute(str, str.bytesize)
      end

      out = +""
      i = 0
      len = str.bytesize
      while i < len
        start = i
        while i < len
          ch = str.getbyte(i)
          break if ch == 38 || ch == 60 || ch == 62 || ch == 34
          i += 1
        end
        out << str.byteslice(start, [i - start, 0].max).to_s if i > start
        break if i >= len

        b = str.getbyte(i)
        if b == 38
          out << "&amp;"
        elsif b == 60
          out << "&lt;"
        elsif b == 62
          out << "&gt;"
        else
          out << "&quot;"
        end
        i += 1
      end
      out
    end

    sig { params(str: String).returns(String) }
    def self.decode_entities(str)
      return str unless str.include?("&")
      if RUBY_ENGINE == "spinel"
        return GooseHtmlBridge.mochi_goose_html_decode_entities(str, str.bytesize)
      end

      out = +""
      i = 0
      len = str.bytesize
      while i < len
        start = i
        while i < len && str.getbyte(i) != 38
          i += 1
        end
        out << str.byteslice(start, [i - start, 0].max).to_s if i > start
        break if i >= len

        decoded, next_i = decode_entity_at(str, i)
        if decoded
          out << decoded
          i = next_i
        else
          out << "&"
          i += 1
        end
      end
      out
    end

    class << self
      extend T::Sig

      private

      sig { params(stack: T::Array[Node], text_buf: String).void }
      def flush_text(stack, text_buf)
        return if text_buf.empty?

        parent = T.must(stack.last)
        decoded = text_buf.include?("&") ? decode_entities(text_buf) : text_buf.dup
        last = parent.children.last
        if last&.text?
          last.content = last.text + decoded
        else
          parent.append_child(Node.new(name: "#text", namespace: parent.namespace, content: decoded))
        end
        text_buf.clear
      end

      sig { params(source: String, start: Integer, node: Node, tag_namespace: String).returns([Integer, T::Boolean]) }
      def parse_attributes(source, start, node, tag_namespace)
        len = source.bytesize
        j = start
        self_closing = T.let(false, T::Boolean)

        while j < len
          j = skip_whitespace(source, j)
          break if j >= len

          b = source.getbyte(j)
          if b == 62 # '>'
            j += 1
            break
          elsif b == 47 # '/'
            if source.getbyte(j + 1) == 62 # '/>'
              self_closing = true
              j += 2
              break
            end
            j += 1
            next
          end

          attr_start = j
          while j < len && attr_name_byte?(source.getbyte(j))
            j += 1
          end
          if j == attr_start
            j += 1
            next
          end

          raw_name = source.byteslice(attr_start, [j - attr_start, 0].max).to_s
          attr_name = tag_namespace == "svg" ? raw_name : raw_name.downcase
          j = skip_whitespace(source, j)

          if j < len && source.getbyte(j) == 61 # '='
            j += 1
            j = skip_whitespace(source, j)
            raw_val = +""
            if j < len
              q = source.getbyte(j)
              if q == 34 || q == 39 # '"' or "'"
                j += 1
                val_start = j
                while j < len && source.getbyte(j) != q
                  j += 1
                end
                raw_val = source.byteslice(val_start, [j - val_start, 0].max).to_s
                j += 1 if j < len && source.getbyte(j) == q
              else
                val_start = j
                while j < len
                  vb = source.getbyte(j)
                  break if vb.nil? || vb <= 32 || vb == 62
                  j += 1
                end
                raw_val = source.byteslice(val_start, [j - val_start, 0].max).to_s
              end
            end
            node.attributes[attr_name] ||= Attribute.new(attr_name, decode_entities(raw_val), boolean: false)
          else
            node.attributes[attr_name] ||= Attribute.new(attr_name, "", boolean: true)
          end
        end

        [j, self_closing]
      end

      sig { params(stack: T::Array[Node], close_name: String).void }
      def pop_matching_tag(stack, close_name)
        idx = stack.length - 1
        while idx >= 1
          if T.must(stack[idx]).name.downcase == close_name
            stack.slice!(idx, stack.length - idx)
            return
          end
          idx -= 1
        end
      end

      sig { params(source: String, tag_lower: String, start: Integer).returns([Integer, Integer]) }
      def find_raw_close_tag(source, tag_lower, start)
        len = source.bytesize
        tag_len = tag_lower.bytesize
        i = start
        while i < len
          if source.getbyte(i) == 60 && source.getbyte(i + 1) == 47 # '</'
            candidate = source.byteslice(i + 2, tag_len)
            if candidate && candidate.downcase == tag_lower
              after = source.getbyte(i + 2 + tag_len)
              if after.nil? || after <= 32 || after == 62 || after == 47
                gt = find_byte(source, 62, i + 2 + tag_len)
                return [i, gt ? gt + 1 : len]
              end
            end
          end
          i += 1
        end
        [len, len]
      end

      sig { params(source: String, start: Integer).returns(T.nilable(Integer)) }
      def find_comment_end(source, start)
        len = source.bytesize
        i = start
        while i + 2 < len
          if source.getbyte(i) == 45 && source.getbyte(i + 1) == 45 && source.getbyte(i + 2) == 62
            return i
          end
          i += 1
        end
        nil
      end

      sig { params(source: String, target: Integer, start: Integer).returns(T.nilable(Integer)) }
      def find_byte(source, target, start)
        len = source.bytesize
        i = start
        while i < len
          return i if source.getbyte(i) == target
          i += 1
        end
        nil
      end

      sig { params(source: String, start: Integer).returns(Integer) }
      def skip_whitespace(source, start)
        len = source.bytesize
        i = start
        while i < len
          b = source.getbyte(i)
          break if b.nil? || b > 32
          i += 1
        end
        i
      end

      sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
      def ascii_alpha?(byte)
        return false unless byte

        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
      end

      sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
      def tag_name_byte?(byte)
        return false unless byte

        byte > 32 && byte != 62 && byte != 47
      end

      sig { params(byte: T.nilable(Integer)).returns(T::Boolean) }
      def attr_name_byte?(byte)
        return false unless byte

        byte > 32 && byte != 61 && byte != 62 && byte != 47
      end

      sig { params(str: String, amp_index: Integer).returns([T.nilable(String), Integer]) }
      def decode_entity_at(str, amp_index)
        len = str.bytesize
        j = amp_index + 1
        limit = [len, j + 16].min
        semi = T.let(nil, T.nilable(Integer))
        while j < limit
          b = str.getbyte(j)
          break if b.nil? || b <= 32 || b == 38 || b == 60
          if b == 59 # ';'
            semi = j
            break
          end
          j += 1
        end
        return [nil, amp_index + 1] unless semi

        body = str.byteslice((amp_index + 1)...semi).to_s
        return [nil, amp_index + 1] if body.empty?

        if body.getbyte(0) == 35 # '#'
          code = parse_numeric_entity(body)
          if code && code > 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF)
            ch = +""
            ch << code
            return [ch, semi + 1]
          end
          return [nil, amp_index + 1]
        end

        named = NAMED_ENTITIES[body.downcase]
        return [named, semi + 1] if named

        [nil, amp_index + 1]
      end

      sig { params(body: String).returns(T.nilable(Integer)) }
      def parse_numeric_entity(body)
        second = body.getbyte(1)
        return nil unless second

        if second == 120 || second == 88 # 'x' or 'X'
          return nil if body.bytesize < 3

          val = 0
          idx = 2
          while idx < body.bytesize
            b = T.must(body.getbyte(idx))
            digit = if b >= 48 && b <= 57
                      b - 48
                    elsif b >= 97 && b <= 102
                      10 + (b - 97)
                    elsif b >= 65 && b <= 70
                      10 + (b - 65)
                    else
                      -1
                    end
            return nil if digit < 0
            val = (val * 16) + digit
            return nil if val > 0x10FFFF
            idx += 1
          end
          val
        else
          val = 0
          idx = 1
          while idx < body.bytesize
            b = T.must(body.getbyte(idx))
            return nil unless b >= 48 && b <= 57

            val = (val * 10) + (b - 48)
            return nil if val > 0x10FFFF
            idx += 1
          end
          val
        end
      end
    end
  end
end
