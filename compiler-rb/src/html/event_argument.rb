# typed: true

require "json"
require "sorbet-runtime"
require_relative "template_expression"
require_relative "template_attributes"

module Mochi
  class EventArgumentDescriptor
    extend T::Sig
    attr_reader :kind, :literal_type, :value
    sig { params(kind: String, literal_type: T.nilable(String), value: T.nilable(String)).void }
    def initialize(kind, literal_type = nil, value = nil); @kind, @literal_type, @value = kind, literal_type, value; end
    sig { returns(EventArgumentDescriptor) }; def self.event = new("event")
    sig { returns(EventArgumentDescriptor) }; def self.element = new("element")
    sig { params(value: String).returns(EventArgumentDescriptor) }; def self.expression(value) = new("expr", nil, value)
    sig { params(value: String).returns(EventArgumentDescriptor) }; def self.literal_string(value) = new("literal", "string", value)
    sig { params(value: String).returns(EventArgumentDescriptor) }; def self.literal_number(value) = new("literal", "number", value)
    sig { params(value: T::Boolean).returns(EventArgumentDescriptor) }; def self.literal_boolean(value) = new("literal", "boolean", value ? "true" : "false")
    sig { returns(EventArgumentDescriptor) }; def self.literal_null = new("literal", "null", "null")
    sig { params(raw: String).returns(EventArgumentDescriptor) }
    def self.parse(raw)
      arg = raw.strip
      return event if %w[$event event].include?(arg)
      return element if %w[$element element].include?(arg)
      if arg.length >= 2 && %w[' "].include?(arg[0]) && arg[-1] == arg[0]
        value = T.must(arg[1...-1])
        return literal_string(value) unless value.include?("\\") || (arg[0] == '"' && /#(?:\{|[@$])/.match?(value))
      end
      return literal_number(arg) if /\A-?\d+\z/.match?(arg)
      return literal_boolean(true) if arg == "true"
      return literal_boolean(false) if arg == "false"
      return literal_null if %w[nil null].include?(arg)
      expression(arg)
    end
    sig { params(descriptors: T::Array[EventArgumentDescriptor]).returns(String) }
    def self.array_json(descriptors)
      JSON.generate(descriptors.map { |item| { "kind" => item.kind, "literal_type" => item.literal_type, "value" => item.value } })
    end
  end

  class EventCall
    extend T::Sig
    MODIFIERS = T.let(%w[prevent stop self].freeze, T::Array[String])
    attr_reader :event_name, :method_name, :arguments, :span, :modifiers
    sig { params(event_name: String, method_name: String, arguments: T::Array[String], span: T.untyped).void }
    def initialize(event_name, method_name, arguments, span = nil)
      @event_name, @method_name, @arguments, @span = event_name, method_name, arguments, span
      @modifiers = event_name.split(".", 2)[1]&.split(".") || []
    end
    sig { returns(String) }; def event = (@event_name.start_with?("on:") ? @event_name[3..] : @event_name.start_with?("on") ? @event_name[2..] : @event_name).split(".", 2).first
    sig { returns(T::Boolean) }; def component? = @event_name.start_with?("on:")
  end

  # Lower bind:value and bind:checked into a property slot plus one event
  # action. The temporary marker lets the row compiler keep the setter and an
  # authored handler in the same VM callback.
  class BoundProperty
    extend T::Sig

    sig { params(value: String, name: String, parser: TemplateExpressionParser).returns(TemplateExpression) }
    def self.expression(value, name, parser)
      normalized = /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(value.strip) ? "{#{value.strip}}" : value
      expressions = parser.scan(normalized, "prop")
      unless expressions.length == 1 && T.must(expressions.first).full_text(normalized) == normalized.strip
        raise TemplateExpressionError, "bind:#{name} requires exactly one @ivar placeholder"
      end
      expression = T.must(expressions.first)
      unless /\A@[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(expression.source)
        raise TemplateExpressionError, "bind:#{name} requires an instance variable, got #{expression.source}"
      end
      expression
    end

    sig { params(name: String, tag: String).returns(String) }
    def self.event(name, tag)
      name == "checked" || tag.downcase == "select" ? "change" : "input"
    end
  end

  class TemplateExpressionError < StandardError; end

end
