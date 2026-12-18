# typed: strict

require "pathname"
require "sorbet-runtime"
require_relative "../compat/yaml_subset"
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
          data = YamlSubset.load_single_mapping(content, path)
          root_node = YamlSubset.parse_single_mapping(content, path)
          unknown = data.keys - %w[version include exclude rules]
          unless unknown.empty?
            key_node = root_node.key_node(T.must(unknown.first))
            raise ConfigError.new(path, "unknown config key '#{unknown.first}'", key_node&.line, key_node&.column)
          end
          unless data.key?("version")
            raise ConfigError.new(path, "missing required key 'version'", root_node.line, root_node.column)
          end
          version_value = data["version"]
          version_node = root_node.value_node("version")
          unless version_value.is_a?(Integer) && version_value == 1 && plain_scalar_value(root_node, "version") == "1"
            if version_value.is_a?(Integer) && plain_scalar_value(root_node, "version") == version_value.to_s
              raise ConfigError.new(path, "unsupported config version '#{version_value}'; expected 1", version_node&.line, version_node&.column)
            end
            raise ConfigError.new(path, "version must be the integer 1", version_node&.line, version_node&.column)
          end
          includes = parse_globs(data.fetch("include", DEFAULT_INCLUDE), path, "include", root_node.value_node("include"))
          excludes = parse_globs(data.fetch("exclude", []), path, "exclude", root_node.value_node("exclude"))
          rules = RuleRegistry.default_rules
          rule_overrides = data.fetch("rules", {})
          rules_node = mapping_child(root_node, "rules")
          raise ConfigError.new(path, "rules must be a mapping", rules_node&.line, rules_node&.column) unless rule_overrides.is_a?(Hash)
          rule_overrides.each do |id, value|
            raise ConfigError.new(path, "rule ids must be strings") unless id.is_a?(String)
            key_node = T.let(rules_node.is_a?(YamlSubset::MappingNode) ? rules_node.key_node(id) : nil, T.nilable(YamlSubset::ScalarNode))
            definition = RuleRegistry.definition(id)
            raise ConfigError.new(path, "unknown rule '#{id}'", key_node&.line, key_node&.column) unless definition
            raise ConfigError.new(path, "rule '#{id}' is always enabled and cannot be configured", key_node&.line, key_node&.column) unless definition.configurable
            ast_value = rules_node.is_a?(YamlSubset::MappingNode) ? mapping_child(rules_node, id) : nil
            rules[id] = parse_rule_settings(definition, normalize_off(value, ast_value), path, id, ast_value)
          end
          new(path: path, root: config_root, project_root: project_root, include_globs: includes, exclude_globs: excludes, rules: rules)
        rescue YamlSubset::Error => error
          raise ConfigError.new(error.path, error.message, error.line, error.column)
        rescue Errno::EACCES, Errno::EIO => error
          raise ConfigError.new(path, "cannot read config: #{error.message}")
        end

        sig { params(value: T.untyped, path: String, context: String, node: T.nilable(YamlSubset::Node)).returns(T::Array[String]) }
        def parse_globs(value, path, context, node = nil)
          raise ConfigError.new(path, "#{context} must be a sequence", node&.line, node&.column) unless value.is_a?(Array)
          value.each_with_index.map do |glob, index|
            item_node = node.is_a?(YamlSubset::SequenceNode) ? node.items[index] : nil
            raise ConfigError.new(path, "#{context} entries must be strings", item_node&.line, item_node&.column) unless glob.is_a?(String)
            raise ConfigError.new(path, "#{context} glob must not be empty", item_node&.line, item_node&.column) if glob.empty?
            if Pathname.new(glob).absolute? || glob.split("/").include?("..")
              raise ConfigError.new(path, "#{context} glob '#{glob}' must be relative to the config directory and not escape it", item_node&.line, item_node&.column)
            end
            begin
              File.fnmatch?(glob, "probe/path.rb", File::FNM_EXTGLOB | File::FNM_PATHNAME)
            rescue ArgumentError
              raise ConfigError.new(path, "malformed #{context} glob '#{glob}'", item_node&.line, item_node&.column)
            end
            glob
          end
        end

        sig { params(definition: RuleDefinition, value: T.untyped, path: String, id: String, node: T.nilable(YamlSubset::Node)).returns(RuleSettings) }
        def parse_rule_settings(definition, value, path, id, node = nil)
          options = definition.default_options.dup
          if value.is_a?(String)
            level = value
            level_node = node
          elsif value.is_a?(Hash)
            unknown = value.keys - (["severity"] + options.keys)
            unless unknown.empty?
              unknown_node = node.is_a?(YamlSubset::MappingNode) ? node.key_node(unknown.first.to_s) : node
              raise ConfigError.new(path, "unknown option '#{unknown.first}' for rule '#{id}'", unknown_node&.line, unknown_node&.column)
            end
            level = value["severity"]
            level_node = node.is_a?(YamlSubset::MappingNode) ? node.value_node("severity") : node
            raise ConfigError.new(path, "rule '#{id}' requires a severity", node&.line, node&.column) unless level
            options.each_key do |name|
              next unless value.key?(name)
              candidate = value[name]
              unless candidate.is_a?(Integer) && candidate.positive?
                opt_node = node.is_a?(YamlSubset::MappingNode) ? node.value_node(name) : node
                raise ConfigError.new(path, "option '#{name}' for rule '#{id}' must be a positive integer", opt_node&.line, opt_node&.column)
              end
              options[name] = candidate
            end
          else
            raise ConfigError.new(path, "rule '#{id}' must be a severity or mapping", node&.line, node&.column)
          end
          unless %w[error warning off].include?(level)
            raise ConfigError.new(path, "invalid severity '#{level}' for rule '#{id}'", level_node&.line, level_node&.column)
          end
          RuleSettings.new(level.to_sym, options)
        end

        sig { params(node: YamlSubset::MappingNode, key: String).returns(T.nilable(String)) }
        def plain_scalar_value(node, key)
          node.entries.each do |name, value|
            return value.raw_text if name.value == key && value.is_a?(YamlSubset::ScalarNode) && value.plain?
          end
          nil
        end

        sig { params(node: YamlSubset::Node, key: String).returns(T.nilable(YamlSubset::Node)) }
        def mapping_child(node, key)
          return nil unless node.is_a?(YamlSubset::MappingNode)
          node.entries.each do |name, value|
            return value if name.value == key
          end
          nil
        end

        sig { params(value: T.untyped, node: T.nilable(YamlSubset::Node)).returns(T.untyped) }
        def normalize_off(value, node)
          if node.is_a?(YamlSubset::MappingNode)
            severity = mapping_child(node, "severity")
            if severity.is_a?(YamlSubset::ScalarNode) && severity.plain? && severity.raw_text == "off"
              return "off" if value == false
              return value.merge("severity" => "off") if value.is_a?(Hash)
            end
          end
          return "off" if value == false && node.is_a?(YamlSubset::ScalarNode) && node.plain? && node.raw_text == "off"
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
