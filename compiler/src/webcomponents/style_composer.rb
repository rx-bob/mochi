# typed: true

require "digest/sha1"
require "set"
require "sorbet-runtime"
require_relative "resource_manifest"

module Mochi
  class CssComposition
    extend T::Sig
    attr_reader :css, :resources
    sig { params(css: String, resources: T::Array[PackageResource]).void }
    def initialize(css:, resources:); @css, @resources = css, resources; end
    sig { returns(T::Array[String]) }; def style_resource_ids = @resources.map(&:id)
  end

  class StyleComposer
    extend T::Sig
    class ImportRef
      extend T::Sig
      attr_reader :path, :line
      sig { params(path: String, line: Integer).void }
      def initialize(path:, line:); @path, @line = path, line; end
    end
    sig { params(component_name: String, source_path: String, display_path: T.nilable(String), fragment_cache: T.nilable(T::Hash[String, T.untyped])).void }
    def initialize(component_name:, source_path:, display_path: nil, fragment_cache: nil)
      @component_name, @source_path = component_name, source_path
      @display_path = display_path || source_path
      @resources, @style_ids = [], []
      @seen_ids, @seen_paths = Set.new, Set.new
      @fragment_cache = fragment_cache
    end

    sig { params(css: String).returns(CssComposition) }
    def compose(css)
      local, imports = scan(css, @display_path, "component '#{@component_name}'")
      imports.each { |item| collect_fragment(item.path, item.line, File.dirname(@source_path), [@source_path]) }
      CssComposition.new(css: local.strip, resources: @resources)
    end

    private

    sig { params(import_path: String, line: Integer, base: String, stack: T::Array[String]).void }
    def collect_fragment(import_path, line, base, stack)
      path = File.expand_path(import_path, base)
      raise "Component '#{@component_name}' has a CSS import cycle at #{import_path}: #{(stack + [path]).join(' -> ')}" if stack.include?(path)
      return if @seen_paths.include?(path)
      unless File.file?(path)
        raise "Component '#{@component_name}' CSS import #{import_path.inspect} at #{@display_path}:#{line} was not found (resolved to #{path})"
      end
      @seen_paths.add(path)
      cached = @fragment_cache && @fragment_cache[path]
      if cached
        local, imports, cached_id = cached
      else
        content = File.read(path)
        local, imports = scan(content, path, "CSS fragment #{path.inspect} imported by component '#{@component_name}'")
        trimmed = local.strip
        cached_id = trimmed.empty? ? nil : "css-#{Digest::SHA1.hexdigest(trimmed)[0, 16]}"
        local = trimmed
        @fragment_cache[path] = [local, imports, cached_id] if @fragment_cache
      end
      imports.each { |item| collect_fragment(item.path, item.line, File.dirname(path), stack + [path]) }
      return if local.empty?
      id = cached_id || "css-#{Digest::SHA1.hexdigest(local)[0, 16]}"
      return if @seen_ids.include?(id)
      @seen_ids.add(id)
      @resources << PackageResource.new(id: id, kind: "style", text: local, source_path: path)
      @style_ids << id
    end

    sig { params(css: String, path: String, context: String).returns([String, T::Array[T.untyped]]) }
    def scan(css, path, context)
      if !css.include?("@import") && !css.include?("\#{") && !css.include?("/*") && !css.include?("\"") && !css.include?("'")
        depth = 0
        line = 1
        i = 0
        len = css.bytesize
        while i < len
          byte = css.getbyte(i)
          if byte == 123
            depth += 1
          elsif byte == 125
            fail_css(context, path, line, "unexpected closing brace") if depth.zero?
            depth -= 1
          elsif byte == 10
            line += 1
          end
          i += 1
        end
        fail_css(context, path, line, "unclosed block") unless depth.zero?
        return [css, []]
      end
      imports = []
      local = +""
      segment = T.let(0, Integer)
      i = T.let(0, Integer)
      line = T.let(1, Integer)
      depth = T.let(0, Integer)
      seen_css = T.let(false, T::Boolean)
      while i < css.bytesize
        byte = css.getbyte(i)
        if byte == 47 && css.getbyte(i + 1) == 42
          ending = css.index("*/", i + 2)
          fail_css(context, path, line, "unclosed comment") unless ending
          ending = T.must(ending)
          line += T.must(css.byteslice(i, [ending + 2 - i, 0].max)).count("\n")
          i = ending + 2
        elsif byte == 34 || byte == 39
          quote = T.let(T.must(byte), Integer)
          cursor = T.let(i + 1, Integer)
          escaped = T.let(false, T::Boolean)
          while cursor < css.bytesize
            current = css.getbyte(cursor)
            if escaped then escaped = false
            elsif current == 92 then escaped = true
            elsif current == quote then cursor += 1; break
            end
            cursor += 1
          end
          fail_css(context, path, line, "unclosed string") unless css.getbyte(cursor - 1) == quote
          part = css.byteslice(i, [cursor - i, 0].max)
          line += T.must(part).count("\n")
          seen_css = true if depth.zero?
          i = cursor
        elsif byte == 123
          depth += 1
          seen_css = true if depth == 1
          i += 1
        elsif byte == 125
          fail_css(context, path, line, "unexpected closing brace") if depth.zero?
          depth -= 1
          i += 1
        elsif byte == 35 && css.getbyte(i + 1) == 123
          fail_css(context, path, line, "CSS interpolation is not supported; use a build-time fragment or a custom property")
        elsif byte == 64 && depth.zero? && css.byteslice(i, 7) == "@import" && ((nb = css.getbyte(i + 7)).nil? || nb == 9 || nb == 10 || nb == 12 || nb == 13 || nb == 32)
          fail_css(context, path, line, "@import must appear before local CSS") if seen_css
          ref, ending, newlines = parse_import(css, i, path, context, line)
          local << css.byteslice(segment, [i - segment, 0].max).to_s
          imports << ref
          line += newlines
          i = ending
          segment = i
        else
          seen_css = true if depth.zero? && byte && byte != 9 && byte != 10 && byte != 12 && byte != 13 && byte != 32
          line += 1 if byte == 10
          i += 1
        end
      end
      fail_css(context, path, line, "unclosed block") unless depth.zero?
      local << css.byteslice(segment, [css.bytesize - segment, 0].max).to_s
      [local, imports]
    end

    sig { params(css: String, index: Integer, path: String, context: String, line: Integer).returns([T.untyped, Integer, Integer]) }
    def parse_import(css, index, path, context, line)
      cursor = index + 7
      cursor += 1 while (current = css.getbyte(cursor)) && current <= 32
      if css.byteslice(cursor, 4) == "url("
        cursor += 4
        cursor += 1 while (current = css.getbyte(cursor)) && current <= 32
      end
      quote = css.getbyte(cursor)
      fail_css(context, path, line, 'unsupported @import syntax; use @import "fragment.css";') unless quote == 34 || quote == 39
      start = cursor + 1
      cursor = start
      while cursor < css.bytesize && css.getbyte(cursor) != quote
        cur = css.getbyte(cursor)
        fail_css(context, path, line, "CSS import path cannot span lines") if cur == 10 || cur == 13
        cursor += cur == 92 ? 2 : 1
      end
      fail_css(context, path, line, "unclosed CSS import path") if cursor >= css.bytesize
      import_path = css.byteslice(start, [cursor - start, 0].max)
      cursor += 1
      cursor += 1 while (current = css.getbyte(cursor)) && current <= 32
      cursor += 1 if css.getbyte(cursor) == 41
      cursor += 1 while (current = css.getbyte(cursor)) && current <= 32
      fail_css(context, path, line, "CSS import must end with a semicolon") unless css.getbyte(cursor) == 59
      ending = cursor + 1
      [ImportRef.new(path: T.must(import_path), line: line), ending, T.must(css.byteslice(index, [ending - index, 0].max)).count("\n")]
    end

    sig { params(context: String, path: String, line: Integer, message: String).returns(T.noreturn) }
    def fail_css(context, path, line, message)
      raise "#{context} CSS parse error at #{path}:#{line}: #{message}"
    end
  end
end
