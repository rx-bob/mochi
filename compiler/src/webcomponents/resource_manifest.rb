# typed: true

require "set"

module Mochi
  class PackageResource
    extend T::Sig
    sig { returns(String) }
    attr_reader :id
    sig { returns(String) }
    attr_reader :kind
    sig { returns(T.nilable(String)) }
    attr_reader :text
    sig { returns(T.nilable(String)) }
    attr_reader :output_file
    sig { returns(T.nilable(String)) }
    attr_reader :source_path

    sig { params(id: String, kind: String, text: T.nilable(String), output_file: T.nilable(String), source_path: T.nilable(String)).void }
    def initialize(id:, kind:, text: nil, output_file: nil, source_path: nil)
      @id, @kind, @text, @output_file, @source_path = id, kind, text, output_file, source_path
    end
  end

  class HelperUnit
    extend T::Sig
    sig { returns(String) }
    attr_reader :key
    sig { returns(String) }
    attr_reader :source
    sig { returns(String) }
    attr_reader :origin
    sig { returns(T.nilable(String)) }
    attr_reader :absolute_path
    sig { params(key: String, source: String, origin: String, absolute_path: T.nilable(String)).void }
    def initialize(key:, source:, origin:, absolute_path: nil)
      @key, @source, @origin, @absolute_path = key, source, origin, absolute_path
    end
  end

  class PreludeSource
    extend T::Sig
    sig { returns(String) }
    attr_reader :absolute_path
    sig { returns(String) }
    attr_reader :source_path
    sig { returns(String) }
    attr_reader :source
    sig { returns(T.nilable(String)) }
    attr_accessor :cached_imports_and_symbols
    sig { params(absolute_path: String, source_path: String, source: String, cached_imports_and_symbols: T.nilable(String)).void }
    def initialize(absolute_path:, source_path:, source:, cached_imports_and_symbols: nil)
      @absolute_path, @source_path, @source = absolute_path, source_path, source
      @cached_imports_and_symbols = cached_imports_and_symbols
    end
  end

  class MochiComponent
    extend T::Sig
    sig { returns(String) }
    attr_accessor :absolute_path
    sig { returns(String) }
    attr_accessor :name
    sig { returns(T::Array[String]) }
    attr_accessor :imports
    sig { returns(String) }
    attr_accessor :ruby_code
    sig { returns(T.untyped) }
    attr_accessor :manifest
    sig { returns(String) }
    attr_accessor :html
    sig { returns(String) }
    attr_accessor :css
    sig { returns(Integer) }
    attr_accessor :class_line
    sig { returns(String) }
    attr_accessor :source_path
    sig { returns(Integer) }
    attr_accessor :source_line_offset
    sig { returns(String) }
    attr_accessor :original_source
    sig { returns(T.nilable(String)) }
    attr_accessor :cached_imports_and_symbols

    sig { params(absolute_path: String, name: String, imports: T::Array[String], ruby_code: String, manifest: T.untyped, html: String, css: String, class_line: Integer, source_path: T.nilable(String), source_line_offset: Integer).void }
    def initialize(absolute_path:, name:, imports:, ruby_code:, manifest:, html:, css:, class_line: 0, source_path: nil, source_line_offset: 1)
      @absolute_path, @name, @imports, @ruby_code = absolute_path, name, imports, ruby_code
      @manifest, @html, @css, @class_line = manifest, html, css, class_line
      @source_path = source_path || absolute_path
      @source_line_offset = source_line_offset
      @original_source = ""
      @cached_imports_and_symbols = T.let(nil, T.nilable(String))
    end
  end

  class IconAssetCollector
    extend T::Sig
    ICON_NAME = T.let(/\A[a-z0-9][a-z0-9-]*\z/, Regexp)
    EXPLICIT_ICON = T.let(/MochiIcons\.icon\s*\(\s*(?:"([a-z0-9][a-z0-9-]*)"|'([a-z0-9][a-z0-9-]*)'|:([a-z_][a-z0-9_-]*))/, Regexp)
    HTML_ICON_ATTR = T.let(/\bicon\s*=\s*["']([a-z0-9][a-z0-9-]*)["']/, Regexp)
    QUOTED_NAME = T.let(/["']([a-z0-9][a-z0-9-]*)["']/, Regexp)

    sig { params(icon_dir: T.nilable(String)).void }
    def initialize(icon_dir)
      @icon_dir = icon_dir
      @available = {}
      @requested = Set.new
      @sources = {}
      if icon_dir && File.directory?(icon_dir)
        Dir.glob(File.join(icon_dir, "*.svg")).sort.each do |path|
          name = File.basename(path, ".svg")
          @available[name] = path if ICON_NAME.match?(name)
        end
      end
    end

    sig { params(source_paths: T::Array[String], cached_sources: T::Hash[String, String]).returns(T::Array[PackageResource]) }
    def collect(source_paths, cached_sources = {})
      source_paths.sort.each do |path|
        next unless File.file?(path)
        @sources[path] = cached_sources[path] || File.read(path)
      end
      @sources.each do |path, text|
        scan_explicit(path, text)
        scan_names(text)
        scan_html(text) if path.end_with?(".html", ".htm")
      end
      @requested.to_a.sort.map do |name|
        PackageResource.new(id: "icon:#{name}", kind: "icon", output_file: "mochi-icons/#{name}.svg", source_path: @available.fetch(name))
      end
    end

    private

    sig { params(path: String, text: String).void }
    def scan_explicit(path, text)
      cursor = 0
      while (idx = text.index("MochiIcons.icon", cursor))
        tail = text[idx..].to_s
        if /\AMochiIcons\.icon\s*\(\s*(?:"([a-z0-9][a-z0-9-]*)"|'([a-z0-9][a-z0-9-]*)'|:([a-z_][a-z0-9_-]*))/ =~ tail
          name = $1 || $2 || $3
          if name && !@available.key?(name)
            location = "#{path}:#{T.must(text[0...idx]).count("\n") + 1}"
            raise "Component icon MochiIcons.icon(#{name.inspect}) at #{location} requires an icons/ directory with #{name}.svg" unless @icon_dir && File.directory?(@icon_dir)
            raise "Component icon MochiIcons.icon(#{name.inspect}) at #{location} has no build asset #{File.join(@icon_dir, "#{name}.svg")}"
          end
        end
        cursor = idx + 15
      end
    end

    sig { params(text: String).void }
    def scan_names(text)
      return if @available.empty?
      text.scan(QUOTED_NAME) do |captures|
        name = T.cast(captures, T::Array[String]).first
        @requested.add(name) if name && @available.key?(name)
      end
    end

    sig { params(text: String).void }
    def scan_html(text)
      return if @available.empty?
      text.scan(HTML_ICON_ATTR) do |captures|
        name = T.cast(captures, T::Array[String]).first
        @requested.add(name) if name && @available.key?(name)
      end
    end
  end
end
