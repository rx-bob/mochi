# typed: strict

require "pathname"
require "psych"
require "sorbet-runtime"
require_relative "diagnostic"
require_relative "rule_registry"

module Mochi
  module Lint
    class ConfigError < StandardError
      extend T::Sig
      sig { returns(String) }; attr_reader :path
      sig { returns(T.nilable(Integer)) }; attr_reader :line, :column
      sig { params(path: String, message: String, line: T.nilable(Integer), column: T.nilable(Integer)).void }
      def initialize(path, message, line = nil, column = nil)
        @path = T.let(path, String)
        @line = T.let(line, T.nilable(Integer))
        @column = T.let(column, T.nilable(Integer))
        super(message)
      end
      sig { returns(String) }
      def location = @line ? "#{@path}:#{@line}:#{@column || 1}" : @path
    end

    class Config
      extend T::Sig
      CONFIG_FILE = T.let(".mochi-lint.yml", String)
      DEFAULT_INCLUDE = T.let(["lib/**/*.rb"].freeze, T::Array[String])
      PRUNED_DIRECTORIES = T.let(%w[.git node_modules vendor build dist coverage].freeze, T::Array[String])
      ASSET_DIRECTORIES = T.let(["public"].freeze, T::Array[String])

      sig { returns(T.nilable(String)) }; attr_reader :path
      sig { returns(String) }; attr_reader :root, :project_root
      sig { returns(T::Array[String]) }; attr_reader :include_globs, :exclude_globs
      sig { returns(T::Hash[String, RuleSettings]) }; attr_reader :rules
      sig { params(path: T.nilable(String), root: String, project_root: String, include_globs: T::Array[String], exclude_globs: T::Array[String], rules: T::Hash[String, RuleSettings]).void }
      def initialize(path:, root:, project_root:, include_globs:, exclude_globs:, rules:)
        @path = T.let(path, T.nilable(String))
        @root = T.let(root, String)
        @project_root = T.let(project_root, String)
        @include_globs = T.let(include_globs, T::Array[String])
        @exclude_globs = T.let(exclude_globs, T::Array[String])
        @rules = T.let(rules, T::Hash[String, RuleSettings])
      end

      sig { params(project_root: String, project_explicit: T::Boolean, explicit_config: T.nilable(String), working_directory: String).returns(Config) }
      def self.load(project_root, project_explicit:, explicit_config:, working_directory:)
        requested = canonical_directory(project_root)
        config_path = if explicit_config
                        expanded = File.expand_path(explicit_config, working_directory)
                        raise ConfigError.new(expanded, File.exist?(expanded) ? "config path is not a file" : "config file not found") unless File.file?(expanded)
                        File.realpath(expanded)
                      else
                        discover(requested)
                      end
        return new(path: nil, root: requested, project_root: requested, include_globs: DEFAULT_INCLUDE.dup, exclude_globs: [], rules: RuleRegistry.default_rules) unless config_path

        config_root = File.realpath(File.dirname(config_path))
        effective_project = project_explicit ? requested : config_root
        unless inside?(effective_project, config_root) || inside?(config_root, effective_project)
          raise ConfigError.new(config_path, "config directory '#{config_root}' is not compatible with project '#{effective_project}'")
        end
        parse_file(config_path, effective_project, config_root)
      end

      sig { params(rule: String).returns(RuleSettings) }
      def settings_for(rule) = @rules.fetch(rule) { raise KeyError, "unknown lint rule '#{rule}'" }
      sig { params(relative_path: String).returns(T::Boolean) }
      def include_match?(relative_path) = @include_globs.any? { |glob| glob_match?(glob, relative_path) }
      sig { params(relative_path: String).returns(T::Boolean) }
      def exclude_match?(relative_path) = @exclude_globs.any? { |glob| glob_match?(glob, relative_path) }

      class << self
        extend T::Sig

        sig { params(path: String, project_root: String, config_root: String).returns(Config) }
        def parse_file(path, project_root, config_root)
          content = File.read(path)
          stream = Psych.parse_stream(content)
          docs = stream.children
          raise ConfigError.new(path, "config must contain exactly one YAML document") unless docs.length == 1
          root_node = docs.first.root
          raise ConfigError.new(path, "config must be a mapping") unless root_node.is_a?(Psych::Nodes::Mapping)
          validate_unique_keys!(root_node, path)
          data = Psych.safe_load(content, permitted_classes: [], permitted_symbols: [], aliases: false)
          raise ConfigError.new(path, "config must be a mapping") unless data.is_a?(Hash)
          data.each_key { |key| raise ConfigError.new(path, "config keys must be strings") unless key.is_a?(String) }
          unknown = data.keys - %w[version include exclude rules]
          raise ConfigError.new(path, "unknown config key '#{unknown.first}'") unless unknown.empty?
          unless data["version"] == 1 && plain_scalar_value(root_node, "version") == "1"
            raise ConfigError.new(path, "version must be the integer 1")
          end
          includes = parse_globs(data.fetch("include", DEFAULT_INCLUDE), path, "include")
          excludes = parse_globs(data.fetch("exclude", []), path, "exclude")
          rules = RuleRegistry.default_rules
          rule_overrides = data.fetch("rules", {})
          raise ConfigError.new(path, "rules must be a mapping") unless rule_overrides.is_a?(Hash)
          rules_node = mapping_child(root_node, "rules")
          rule_overrides.each do |id, value|
            raise ConfigError.new(path, "rule ids must be strings") unless id.is_a?(String)
            definition = RuleRegistry.definition(id)
            raise ConfigError.new(path, "unknown rule '#{id}'") unless definition
            raise ConfigError.new(path, "rule '#{id}' is always enabled and cannot be configured") unless definition.configurable
            ast_value = rules_node.is_a?(Psych::Nodes::Mapping) ? mapping_child(rules_node, id) : nil
            rules[id] = parse_rule_settings(definition, normalize_off(value, ast_value), path, id)
          end
          new(path: path, root: config_root, project_root: project_root, include_globs: includes, exclude_globs: excludes, rules: rules)
        rescue Psych::Exception => error
          raise ConfigError.new(path, "invalid YAML: #{error.message}")
        rescue Errno::EACCES, Errno::EIO => error
          raise ConfigError.new(path, "cannot read config: #{error.message}")
        end

        sig { params(value: T.untyped, path: String, context: String).returns(T::Array[String]) }
        def parse_globs(value, path, context)
          raise ConfigError.new(path, "#{context} must be a sequence") unless value.is_a?(Array)
          value.map do |glob|
            raise ConfigError.new(path, "#{context} entries must be strings") unless glob.is_a?(String)
            raise ConfigError.new(path, "#{context} glob must not be empty") if glob.empty?
            if Pathname.new(glob).absolute? || glob.split("/").include?("..")
              raise ConfigError.new(path, "#{context} glob '#{glob}' must be relative to the config directory and not escape it")
            end
            begin
              File.fnmatch?(glob, "probe/path.rb", File::FNM_EXTGLOB | File::FNM_PATHNAME)
            rescue ArgumentError
              raise ConfigError.new(path, "malformed #{context} glob '#{glob}'")
            end
            glob
          end
        end

        sig { params(definition: RuleDefinition, value: T.untyped, path: String, id: String).returns(RuleSettings) }
        def parse_rule_settings(definition, value, path, id)
          options = definition.default_options.dup
          if value.is_a?(String)
            level = value
          elsif value.is_a?(Hash)
            unknown = value.keys - (["severity"] + options.keys)
            raise ConfigError.new(path, "unknown option '#{unknown.first}' for rule '#{id}'") unless unknown.empty?
            level = value["severity"]
            raise ConfigError.new(path, "rule '#{id}' requires a severity") unless level
            options.each_key do |name|
              next unless value.key?(name)
              candidate = value[name]
              unless candidate.is_a?(Integer) && candidate.positive?
                raise ConfigError.new(path, "option '#{name}' for rule '#{id}' must be a positive integer")
              end
              options[name] = candidate
            end
          else
            raise ConfigError.new(path, "rule '#{id}' must be a severity or mapping")
          end
          raise ConfigError.new(path, "invalid severity '#{level}' for rule '#{id}'") unless %w[error warning off].include?(level)
          RuleSettings.new(level.to_sym, options)
        end

        sig { params(node: Psych::Nodes::Node, path: String).void }
        def validate_unique_keys!(node, path)
          case node
          when Psych::Nodes::Mapping
            names = []
            node.children.each_slice(2) do |key, value|
              unless key.is_a?(Psych::Nodes::Scalar) && key.tag.nil?
                raise ConfigError.new(path, "mapping keys must be strings", key.start_line + 1, key.start_column + 1)
              end
              names << key.value
              validate_unique_keys!(value, path)
            end
            duplicate = names.group_by(&:itself).find { |_name, occurrences| occurrences.length > 1 }
            raise ConfigError.new(path, "duplicate key '#{duplicate.first}' in config") if duplicate
          when Psych::Nodes::Sequence
            node.children.each { |child| validate_unique_keys!(child, path) }
          end
        end

        sig { params(node: Psych::Nodes::Mapping, key: String).returns(T.nilable(String)) }
        def plain_scalar_value(node, key)
          node.children.each_slice(2) do |name, value|
            return value.value if name.is_a?(Psych::Nodes::Scalar) && name.value == key && value.is_a?(Psych::Nodes::Scalar) && value.plain
          end
          nil
        end

        sig { params(node: Psych::Nodes::Node, key: String).returns(T.nilable(Psych::Nodes::Node)) }
        def mapping_child(node, key)
          return nil unless node.is_a?(Psych::Nodes::Mapping)
          node.children.each_slice(2) do |name, value|
            return value if name.is_a?(Psych::Nodes::Scalar) && name.value == key
          end
          nil
        end

        sig { params(value: T.untyped, node: T.nilable(Psych::Nodes::Node)).returns(T.untyped) }
        def normalize_off(value, node)
          if node.is_a?(Psych::Nodes::Mapping)
            severity = mapping_child(node, "severity")
            if severity.is_a?(Psych::Nodes::Scalar) && severity.plain && severity.value == "off"
              return "off" if value == false
              return value.merge("severity" => "off") if value.is_a?(Hash)
            end
          end
          return "off" if value == false && node.is_a?(Psych::Nodes::Scalar) && node.plain && node.value == "off"
          value
        end

        sig { params(path: String).returns(String) }
        def canonical_directory(path)
          expanded = File.expand_path(path)
          raise ConfigError.new(expanded, "project directory not found") unless Dir.exist?(expanded)
          raise ConfigError.new(expanded, "project directory cannot be a symlink") if File.symlink?(expanded)
          File.realpath(expanded)
        end

        sig { params(start_dir: String).returns(T.nilable(String)) }
        def discover(start_dir)
          current = start_dir
          loop do
            candidate = File.join(current, CONFIG_FILE)
            return File.realpath(candidate) if File.file?(candidate)
            if File.exist?(candidate) || File.symlink?(candidate)
              raise ConfigError.new(candidate, "config path is not a file")
            end
            break if File.exist?(File.join(current, ".git"))
            parent = File.dirname(current)
            break if parent == current
            current = parent
          end
          nil
        end

        sig { params(path: String, root: String).returns(T::Boolean) }
        def inside?(path, root)
          relative = Pathname.new(path).relative_path_from(Pathname.new(root)).to_s
          relative == "." || (!Pathname.new(relative).absolute? && relative != ".." && !relative.start_with?("../"))
        rescue ArgumentError
          false
        end
      end

      private
      sig { params(pattern: String, path: String).returns(T::Boolean) }
      def glob_match?(pattern, path)
        File.fnmatch?(pattern, path, File::FNM_EXTGLOB | File::FNM_PATHNAME | File::FNM_DOTMATCH)
      end
    end
  end
end
