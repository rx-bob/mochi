# typed: strict

require "sorbet-runtime"
require "fileutils"
require "securerandom"
require "tmpdir"
require_relative "../../html/goose_html"

module Mochi
  # Owns one isolated, deterministic copy of the user's build inputs.
  class BuilderMan
    extend T::Sig

    STAGED_SOURCE_EXTENSIONS = T.let(
      %w[.rb .css .svg .png .jpg .jpeg .gif .ico .woff .woff2].freeze,
      T::Array[String]
    )

    sig { returns(String) }
    attr_reader :workspace_dir, :input_dir, :build_id

    sig { params(input_dir: String, output_dir: T.nilable(String), in_place: T::Boolean).void }
    def initialize(input_dir, output_dir = nil, in_place: false)
      expanded_input = File.expand_path(input_dir)
      raise "Input directory does not exist: #{input_dir}" unless Dir.exist?(expanded_input)
      raise "Input directory cannot be a symlink: #{input_dir}" if File.symlink?(expanded_input)

      @input_dir = T.let(File.realpath(expanded_input), String)
      @excluded_path = T.let(output_dir && BuildPath.canonical(output_dir), T.nilable(String))
      @build_id = T.let(SecureRandom.hex(16), String)
      @in_place = T.let(in_place, T::Boolean)
      @workspace_dir = T.let(in_place ? @input_dir : self.class.create_workspace, String)
      @cleaned = T.let(false, T::Boolean)
      @staged_sources = T.let({}, T::Hash[String, String])
    end

    sig { returns(String) }
    def self.create_workspace
      10.times do
        path = File.join(Dir.tmpdir, "mochi-build-#{SecureRandom.hex(16)}")
        begin
          Dir.mkdir(path)
          return path
        rescue Errno::EEXIST
          next
        end
      end
      raise "Unable to allocate a unique Mochi build workspace"
    end

    sig { returns(String) }
    def build_dir
      @workspace_dir
    end

    sig { returns(String) }
    def ruby_src_dir
      File.join(@workspace_dir, "src")
    end

    sig { returns(String) }
    def pre_tp_dir
      @in_place ? @input_dir : File.join(@workspace_dir, "pre_tp")
    end

    sig { returns(T::Array[String]) }
    def staged_ruby_source_paths
      @staged_sources.keys.sort
    end

    sig { params(path: String).returns(T.nilable(String)) }
    def staged_ruby_source(path)
      @staged_sources[path]
    end

    sig { returns(T::Hash[String, String]) }
    def staged_ruby_sources
      @staged_sources
    end

    sig { params(path: String, source: String, write_file: T::Boolean).void }
    def register_generated_ruby_source(path, source, write_file: true)
      File.write(path, source) if write_file
      @staged_sources[File.expand_path(path)] = source
    end

    sig { returns(String) }
    def all_staged_ruby_source
      @staged_sources.values.join("\n")
    end

    sig { params(needle: String).returns(T::Boolean) }
    def staged_ruby_includes?(needle)
      @staged_sources.each_value do |source|
        return true if source.include?(needle)
      end
      false
    end

    sig { params(pattern: Regexp).returns(T::Boolean) }
    def staged_ruby_matches?(pattern)
      @staged_sources.each_value do |source|
        return true if pattern.match?(source)
      end
      false
    end

    sig { params(write_ruby_files: T::Boolean).void }
    def copy_ruby_code_to_pre_tp(write_ruby_files: true)
      FileUtils.mkdir_p(pre_tp_dir) unless @in_place
      source = File.join(@input_dir, "lib")
      return unless Dir.exist?(source)

      if RUBY_ENGINE == "spinel" && !write_ruby_files && @in_place
        pairs = T.let([], T::Array[[String, String]])
        collect_ruby_paths(source, File.join(pre_tp_dir, "lib"), pairs)
        FileOpsBridge.mochi_read_files_batch_reset
        pairs.each { |src_path, _dst_path| FileOpsBridge.mochi_read_files_batch_add(src_path) }
        FileOpsBridge.mochi_read_files_batch_run(4)
        pairs.each_with_index do |(src_path, dst_path), idx|
          content = if FileOpsBridge.mochi_read_files_batch_ok(idx) == 1
                      FileOpsBridge.mochi_read_files_batch_get(idx)
                    else
                      File.read(src_path)
                    end
          @staged_sources[File.expand_path(dst_path)] = content
        end
        FileOpsBridge.mochi_read_files_batch_reset
        return
      end

      copy_required_sources(source, File.join(pre_tp_dir, "lib"), write_ruby_files: write_ruby_files)
    end

    sig { void }
    def copy_ruby_code_base
      FileUtils.mkdir_p(ruby_src_dir)
      copy_tree(pre_tp_dir, ruby_src_dir)
    end

    sig { void }
    def cleanup
      return if @cleaned || @in_place

      FileUtils.rm_rf(@workspace_dir)
      @cleaned = true
    end

    private

    sig { params(source: String, destination: String).void }
    def copy_tree(source, destination)
      Dir.children(source).each do |entry|
        source_path = File.join(source, entry)
        next if @excluded_path && BuildPath.within?(@excluded_path, source_path)

        if File.symlink?(source_path)
          raise "Build input contains a symlink; remove it or copy the target into the project: #{source_path}"
        elsif File.directory?(source_path)
          FileUtils.mkdir_p(File.join(destination, entry))
          copy_tree(source_path, File.join(destination, entry))
        elsif File.file?(source_path)
          FileUtils.cp(source_path, File.join(destination, entry))
        end
      end
    end

    sig { params(source: String, destination: String, pairs: T::Array[[String, String]]).void }
    def collect_ruby_paths(source, destination, pairs)
      Dir.children(source).each do |entry|
        source_path = File.join(source, entry)
        next if @excluded_path && BuildPath.within?(@excluded_path, source_path)

        if File.symlink?(source_path)
          raise "Build input contains a symlink; remove it or copy the target into the project: #{source_path}"
        elsif File.directory?(source_path)
          collect_ruby_paths(source_path, File.join(destination, entry), pairs)
        elsif File.file?(source_path) && File.extname(entry).downcase == ".rb"
          pairs << [source_path, File.join(destination, entry)]
        end
      end
    end

    sig { params(source: String, destination: String, write_ruby_files: T::Boolean).void }
    def copy_required_sources(source, destination, write_ruby_files: true)
      Dir.children(source).each do |entry|
        source_path = File.join(source, entry)
        next if @excluded_path && BuildPath.within?(@excluded_path, source_path)

        if File.symlink?(source_path)
          raise "Build input contains a symlink; remove it or copy the target into the project: #{source_path}"
        elsif File.directory?(source_path)
          copy_required_sources(source_path, File.join(destination, entry), write_ruby_files: write_ruby_files)
        elsif File.file?(source_path) && STAGED_SOURCE_EXTENSIONS.include?(File.extname(entry).downcase)
          staged_path = File.join(destination, entry)
          if File.extname(entry).downcase == ".rb"
            content = File.read(source_path)
            if write_ruby_files
              FileUtils.mkdir_p(destination)
              File.write(staged_path, content)
            end
            @staged_sources[File.expand_path(staged_path)] = content
          else
            unless @in_place
              FileUtils.mkdir_p(destination)
              if RUBY_ENGINE == "spinel"
                rc = FileOpsBridge.mochi_clone_file(source_path, staged_path)
                FileUtils.cp(source_path, staged_path) if rc != 0
              else
                FileUtils.cp(source_path, staged_path)
              end
            end
          end
        end
      end
    end
  end

  # Filesystem rules shared by input staging and output preparation.
  module BuildPath
    extend T::Sig

    ROOT_ASSET_EXTENSIONS = T.let(
      %w[.css .svg .png .jpg .jpeg .gif .ico .woff .woff2].freeze,
      T::Array[String]
    )

    sig { params(path: String).returns(String) }
    def self.canonical(path)
      expanded = File.expand_path(path)
      raise "Build output cannot be a symlink: #{path}" if File.symlink?(expanded)
      return File.realpath(expanded) if File.exist?(expanded)

      missing = T.let([], T::Array[String])
      cursor = expanded
      until File.exist?(cursor)
        parent = File.dirname(cursor)
        raise "Unable to resolve build path: #{path}" if parent == cursor

        missing.unshift(File.basename(cursor))
        cursor = parent
      end

      missing.reduce(File.realpath(cursor)) { |resolved, part| File.join(resolved, part) }
    end

    sig { params(path: String, parent: String).returns(T::Boolean) }
    def self.within?(path, parent)
      path == parent || path.start_with?(parent == "/" ? parent : "#{parent}/")
    end

    sig { params(root: String, excluded_path: String, project_root: T::Boolean).void }
    def self.validate_input_tree(root, excluded_path, project_root: true)
      Dir.children(root).each do |entry|
        child = File.join(root, entry)
        next if within?(excluded_path, child)

        if project_root
          copied_dir = %w[lib public icons].include?(entry)
          copied_file = entry == "index.html" || ROOT_ASSET_EXTENSIONS.include?(File.extname(entry).downcase)
          next unless copied_dir || copied_file
        end

        if File.symlink?(child)
          raise "Build input contains a symlink; remove it or copy the target into the project: #{child}"
        elsif File.directory?(child)
          validate_input_tree(child, excluded_path, project_root: false)
        end
      end
    end
  end
end
