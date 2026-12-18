# typed: strict

require "sorbet-runtime"
require_relative "diagnostic"

module Mochi
  module Lint
    class RuleSettings
      extend T::Sig
      sig { returns(Symbol) }; attr_reader :level
      sig { returns(T::Hash[String, Integer]) }; attr_reader :options
      sig { params(level: Symbol, options: T::Hash[String, Integer]).void }
      def initialize(level, options = {}); @level = T.let(level, Symbol); @options = T.let(options, T::Hash[String, Integer]); end
      sig { returns(T::Boolean) }; def enabled? = @level != :off
      sig { returns(T.nilable(Severity)) }; def severity = @level == :off ? nil : Severity.new(@level)
      sig { params(name: String).returns(T.nilable(Integer)) }; def [](name) = @options[name]
    end

    class RuleDefinition
      extend T::Sig
      sig { returns(String) }; attr_reader :id
      sig { returns(Symbol) }; attr_reader :default_level
      sig { returns(String) }; attr_reader :description
      sig { returns(T::Hash[String, Integer]) }; attr_reader :default_options
      sig { returns(T::Boolean) }; attr_reader :configurable
      sig { params(id: String, default_level: Symbol, description: String, options: T::Hash[String, Integer], configurable: T::Boolean).void }
      def initialize(id:, default_level:, description:, options: {}, configurable: true)
        @id = T.let(id, String)
        @default_level = T.let(default_level, Symbol)
        @description = T.let(description, String)
        @default_options = T.let(options, T::Hash[String, Integer])
        @configurable = T.let(configurable, T::Boolean)
      end
      sig { returns(RuleSettings) }; def default_settings = RuleSettings.new(@default_level, @default_options.dup)
    end

    module RuleRegistry
      extend T::Sig
      RULES = T.let({
        "ruby/syntax" => ["error", "Ruby syntax and Tree-sitter recovery errors", {}, false],
        "analysis/limitation" => ["error", "Source lint cannot analyze exactly", {}, false],
        "lint/suppression" => ["error", "Inline lint suppression directives are valid", {}, false],
        "correctness/unknown-handler" => ["error", "Template event handlers resolve to component methods", {}, true],
        "correctness/method-missing" => ["error", "Components define methods explicitly", {}, true],
        "correctness/timer-callback" => ["error", "Literal Mochi timer callbacks use zero-argument methods", {}, true],
        "correctness/child-props" => ["error", "Child component props match declared contracts", {}, true],
        "correctness/event-payload" => ["error", "Declared child event payloads match schemas", {}, true],
        "components/prop-write" => ["warning", "Declared props remain read-only", {}, true],
        "metrics/method-length" => ["warning", "Ruby method bodies stay within the configured line limit", { "max" => 60 }, true],
        "metrics/html-method-length" => ["warning", "Component html methods stay within the configured line limit", { "max" => 50 }, true],
        "metrics/line-length" => ["off", "Ruby method lines stay within the configured character width", { "max" => 120 }, true],
        "style/css-declaration-lines" => ["warning", "Component CSS separates declarations from braces", {}, true],
        "style/template-block-lines" => ["warning", "Template blocks put their markers on separate lines", {}, true],
        "style/template-element-indent" => ["warning", "Template closing tags align with opening tags", {}, true],
        "style/template-nesting-indent" => ["warning", "Template children indent under their parent", {}, true],
        "metrics/nesting-depth" => ["warning", "Ruby method logic stays within the configured nesting limit", { "max" => 4 }, true],
        "metrics/component-methods" => ["warning", "Components stay within the configured authored method limit", { "max" => 40 }, true],
        "metrics/class-variables" => ["warning", "Components stay within the configured authored state limit", { "max" => 10 }, true],
        "structure/package-files" => ["warning", "Ruby packages stay within the configured file limit", { "max" => 10 }, true],
        "accessibility/control-name" => ["warning", "Interactive controls have an accessible name", {}, true],
        "accessibility/keyboard-activation" => ["warning", "Custom button roles provide keyboard activation", {}, true],
        "templates/unstable-key" => ["off", "Lists use stable row identity", {}, true],
        "migration/css-timer" => ["off", "CSS timer loops migrate to Mochi timers", {}, true],
        "money/float-to-minor-units" => ["off", "Currency display uses exact minor-unit arithmetic", {}, true]
      }.freeze, T::Hash[String, [String, String, T::Hash[String, Integer], T::Boolean]])

      sig { params(id: String).returns(T.nilable(RuleDefinition)) }
      def self.[](id) = definition(id)
      sig { params(id: String).returns(T.nilable(RuleDefinition)) }
      def self.definition(id)
        values = RULES[id]
        values && RuleDefinition.new(id: id, default_level: values[0].to_sym, description: values[1], options: values[2], configurable: values[3])
      end
      sig { params(id: String).returns(RuleDefinition) }
      def self.fetch(id) = definition(id) || raise(KeyError, "unknown lint rule '#{id}'")
      sig { returns(T::Hash[String, RuleSettings]) }
      def self.default_rules = RULES.keys.to_h { |id| [id, T.must(definition(id)).default_settings] }
    end
  end
end
