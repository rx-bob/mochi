# typed: true

require "sorbet-runtime"
require_relative "goose_html"

module Mochi
  class TemplateAttribute
    extend T::Sig
    attr_reader :name, :start, :finish, :value_start, :value_end, :quote, :element_start, :tag
    sig { params(name: String, start: Integer, finish: Integer, value_start: Integer, value_end: Integer, quote: T.nilable(Integer), element_start: Integer, tag: String).void }
    def initialize(name:, start:, finish:, value_start:, value_end:, quote:, element_start: 0, tag: "")
      @name, @start, @finish, @value_start, @value_end = name, start, finish, value_start, value_end
      @quote, @element_start, @tag = quote, element_start, tag
    end
    sig { params(html: String).returns(String) }
    def value(html) = html.byteslice(@value_start, [@value_end - @value_start, 0].max).to_s
  end

  class TemplateAttributes
    extend T::Sig
    NAME_BYTE = T.let(/[A-Za-z0-9_:.\-]/, Regexp)
    sig { params(html: String).returns(T::Array[TemplateAttribute]) }
    def self.scan(html)
      if RUBY_ENGINE == "spinel"
        raw = GooseHtmlBridge.mochi_goose_tpl_scan_attrs(html, html.bytesize)
        unless raw.bytesize == 1 && raw.getbyte(0) == 1
          result = T.let([], T::Array[TemplateAttribute])
          lines = raw.split("\n")
          idx = 0
          while idx < lines.length
            entry = lines[idx]
            idx += 1
            next if entry.nil? || entry.empty?
            parts = entry.split("\t", 8)
            next unless parts.length == 8
            qval = parts[4].to_i
            parsed_quote = qval >= 0 ? qval : nil
            result << TemplateAttribute.new(
              name: parts[7].to_s,
              start: parts[0].to_i,
              finish: parts[1].to_i,
              value_start: parts[2].to_i,
              value_end: parts[3].to_i,
              quote: parsed_quote,
              element_start: parts[5].to_i,
              tag: parts[6].to_s
            )
          end
          return result
        end
      end
      result = []
      i = 0
      while i < html.bytesize
        if html.getbyte(i) == 123
          i = placeholder_end(html, i)
          next
        end
        unless html.getbyte(i) == 60 && html.getbyte(i + 1)&.then { |byte| (65..90).cover?(byte) || (97..122).cover?(byte) }
          if html.byteslice(i, 4) == "<!--"
            i = (html.b.index("-->", i) || html.bytesize - 3) + 3
          else
            i += 1
          end
          next
        end
        element_start = i
        i += 1
        tag_start = i
        i += 1 while i < html.bytesize && NAME_BYTE.match?(T.must(html.getbyte(i)).chr)
        tag = html.byteslice(tag_start, [i - tag_start, 0].max).to_s
        while i < html.bytesize
          i += 1 while i < html.bytesize && html.getbyte(i) && T.must(html.getbyte(i)) <= 32
          break if i >= html.bytesize
          if html.getbyte(i) == 62
            i += 1
            break
          end
          unless html.getbyte(i) && NAME_BYTE.match?(T.must(html.getbyte(i)).chr)
            i += 1
            next
          end
          start = i
          i += 1 while i < html.bytesize && NAME_BYTE.match?(T.must(html.getbyte(i)).chr)
          name = html.byteslice(start, [i - start, 0].max).to_s
          i += 1 while i < html.bytesize && html.getbyte(i) && T.must(html.getbyte(i)) <= 32
          unless html.getbyte(i) == 61
            next
          end
          i += 1
          i += 1 while i < html.bytesize && html.getbyte(i) && T.must(html.getbyte(i)) <= 32
          break if i >= html.bytesize
          quote = [34, 39].include?(html.getbyte(i)) ? html.getbyte(i) : nil
          i += 1 if quote
          value_start = i
          while i < html.bytesize
            byte = html.getbyte(i)
            break if quote ? byte == quote : (byte && (byte <= 32 || byte == 62))
            i = byte == 123 ? placeholder_end(html, i) : i + 1
          end
          value_end = i
          i += 1 if quote && i < html.bytesize
          result << TemplateAttribute.new(name: name, start: start, finish: i, value_start: value_start, value_end: value_end, quote: quote, element_start: element_start, tag: tag)
        end
      end
      T.cast(result, T::Array[TemplateAttribute])
    end

    sig { params(text: String).returns(T::Array[String]) }
    def self.expressions(text)
      found = []
      i = 0
      while i < text.bytesize
        pair = text.byteslice(i, 2)
        if pair == "{{" || pair == "}}"
          i += 2
        elsif text.getbyte(i) == 123
          ending = placeholder_end(text, i)
          found << text.byteslice(i + 1, [ending - i - 2, 0].max).to_s.strip
          i = ending
        else
          i += 1
        end
      end
      T.cast(found, T::Array[String])
    end

    sig { params(html: String, replacements: T::Hash[Integer, String]).returns(String) }
    def self.rewrite(html, replacements)
      cursor = T.let(0, Integer)
      output = +""
      scan(html).each do |attribute|
        replacement = replacements[attribute.start]
        next unless replacement
        output << html.byteslice(cursor, [attribute.start - cursor, 0].max).to_s << replacement
        cursor = attribute.finish
      end
      output << html.byteslice(cursor, [html.bytesize - cursor, 0].max).to_s
    end

    sig { params(html: String, replacements: T::Hash[Integer, String]).returns(String) }
    def self.rewrite_appending(html, replacements)
      edits = T.let([], T::Array[[Integer, Integer, String]])
      insertions = T.let(Hash.new { |hash, key| hash[key] = +"" }, T::Hash[Integer, String])
      scan(html).each do |attribute|
        replacement = replacements[attribute.start]
        next unless replacement
        edit_start = attribute.start
        while edit_start > attribute.element_start && html.getbyte(edit_start - 1) && T.must(html.getbyte(edit_start - 1)) <= 32
          edit_start -= 1
        end
        edits << [edit_start, attribute.finish, ""]
        next if replacement.empty?
        tag_end = html.b.index(">", attribute.finish)
        next unless tag_end
        insertions[tag_end] = insertions.fetch(tag_end, +"") + " #{replacement}"
      end
      insertions.each { |offset, text| edits << [offset, offset, text] }
      output = +""
      cursor = 0
      edits.sort_by { |start, finish, _text| [start, finish] }.each do |start, finish, text|
        output << html.byteslice(cursor, [start - cursor, 0].max).to_s << text
        cursor = finish
      end
      output << html.byteslice(cursor, [html.bytesize - cursor, 0].max).to_s
    end

    sig { params(html: String, start: Integer).returns(Integer) }
    def self.placeholder_end(html, start)
      if RUBY_ENGINE == "spinel"
        res = GooseHtmlBridge.mochi_goose_tpl_placeholder_end(html, html.bytesize, start)
        return res if res >= 0
        raise ArgumentError, "unclosed template placeholder"
      end
      depth = 1
      quote = T.let(nil, T.nilable(Integer))
      escape = T.let(false, T::Boolean)
      i = start + 1
      while i < html.bytesize
        byte = html.getbyte(i)
        if quote
          if escape
            escape = T.let(false, T::Boolean)
          elsif byte == 92
            escape = true
          elsif quote == 34 && byte == 35 && html.getbyte(i + 1) == 123
            i = placeholder_end(html, i + 1) - 1
          elsif byte == quote
            quote = T.let(nil, T.nilable(Integer))
          end
        elsif [34, 39, 96].include?(byte)
          quote = byte
        elsif byte == 37 && (ending = percent_literal_end(html, i))
          i = ending
          next
        elsif byte == 35
          i = (html.b.index("\n", i) || html.bytesize) - 1
        elsif byte == 123
          depth += 1
        elsif byte == 125
          depth -= 1
          return i + 1 if depth.zero?
        end
        i += 1
      end
      raise ArgumentError, "unclosed template placeholder"
    end

  sig { params(text: String, index: Integer).returns(T.nilable(Integer)) }
  def self.percent_literal_end(text, index)
    kind = text.getbyte(index + 1)
    return nil unless kind && "QqWwIiRrSsXx".bytes.include?(kind)
    delimiter = text.getbyte(index + 2)
    return nil unless delimiter
    closing = { 123 => 125, 91 => 93, 40 => 41, 60 => 62 }.fetch(delimiter, delimiter)
    depth = 1
    cursor = index + 3
    interpolate = "QWIrxX".bytes.include?(kind)
    while cursor < text.bytesize
      byte = text.getbyte(cursor)
      if byte == 92
        cursor += 2
        next
      elsif interpolate && byte == 35 && text.getbyte(cursor + 1) == 123
        cursor = placeholder_end(text, cursor + 1)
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
  end
end
