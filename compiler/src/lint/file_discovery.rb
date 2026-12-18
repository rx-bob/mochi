# typed: strict

require "pathname"
require "sorbet-runtime"
require_relative "config"

module Mochi
  module Lint
    class SourceFile
      extend T::Sig
      sig { returns(String) }; attr_reader :absolute_path, :relative_path
      sig { params(absolute_path: String, relative_path: String).void }
      def initialize(absolute_path:, relative_path:)
        @absolute_path = T.let(absolute_path, String)
        @relative_path = T.let(relative_path, String)
      end
    end

    class FileDiscovery
      extend T::Sig
      sig { params(project_root: String, config: Config).returns(T::Array[SourceFile]) }
      def self.discover(project_root, config)
        project = File.realpath(project_root)
        walk_root = if inside?(project, config.root)
                      project
                    elsif inside?(config.root, project)
                      config.root
                    else
                      raise ConfigError.new(config.path || config.root, "config directory '#{config.root}' is not compatible with project '#{project}'")
                    end
        selected = {}
        walk(walk_root, project, config, selected)
        selected.values.sort_by { |file| [file.relative_path, file.absolute_path] }
      end

      class << self
        extend T::Sig
        private

        sig { params(directory: String, project_root: String, config: Config, selected: T::Hash[String, SourceFile]).void }
        def walk(directory, project_root, config, selected)
          Dir.children(directory).sort.each do |name|
            path = File.join(directory, name)
            next if File.symlink?(path)
            if File.directory?(path)
              next if Config::PRUNED_DIRECTORIES.include?(name) || Config::ASSET_DIRECTORIES.include?(name)
              walk(path, project_root, config, selected)
              next
            end
            next unless File.file?(path) && File.extname(path).downcase == ".rb"
            next unless inside?(path, project_root) && inside?(path, config.root)
            relative_config = relative(path, config.root)
            next unless config.include_match?(relative_config) && !config.exclude_match?(relative_config)
            real = File.realpath(path)
            next unless inside?(real, project_root) && inside?(real, config.root)
            selected[real] ||= SourceFile.new(absolute_path: real, relative_path: relative(real, project_root))
          end
        end

        sig { params(path: String, root: String).returns(T::Boolean) }
        def inside?(path, root)
          relative = Pathname.new(path).relative_path_from(Pathname.new(root)).to_s
          relative == "." || (!Pathname.new(relative).absolute? && relative != ".." && !relative.start_with?("../"))
        rescue ArgumentError
          false
        end

        sig { params(path: String, root: String).returns(String) }
        def relative(path, root) = Pathname.new(path).relative_path_from(Pathname.new(root)).to_s
      end
    end
  end
end
