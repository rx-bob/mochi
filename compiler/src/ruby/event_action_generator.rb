# typed: strict

require "sorbet-runtime"
require_relative "../html/event_argument"
require_relative "../html/event_action"

module Mochi
  class EventActionGenerator
    extend T::Sig

    sig { params(methods: T::Hash[String, RubyDef]).returns(T::Hash[String, Integer]) }
    def self.required_arguments(methods)
      methods.transform_values do |method|
        method.parameters.take_while { |parameter| /\A[a-z_][a-zA-Z0-9_]*\z/.match?(parameter) || parameter.start_with?("(") }.length
      end
    end

    sig { params(actions: T::Array[EventAction], arities: T::Hash[String, Integer], indent: String).returns(String) }
    def self.statements(actions, arities, indent)
      actions.map do |action|
        if action.kind == "set"
          "#{indent}#{action.target} = __event[:#{action.property}]"
        else
          args = action.args.map { |argument| ruby_argument(argument) }
          args << "__event" if args.empty? && arities[action.target] == 1
          "#{indent}#{action.target}(#{args.join(', ')})"
        end
      end.join("\n")
    end

    sig { params(argument: EventArgumentDescriptor).returns(String) }
    def self.ruby_argument(argument)
      case argument.kind
      when "event" then "__event"
      when "expr" then argument.value || "nil"
      when "literal"
        case argument.literal_type
        when "string" then literal_string(argument.value || "")
        when "number" then argument.value || "0"
        when "boolean" then argument.value == "true" ? "true" : "false"
        else "nil"
        end
      else
        raise TemplateExpressionError, "DOM elements cannot be passed to Ruby event handlers; use $event"
      end
    end

    sig { params(value: String).returns(String) }
    def self.literal_string(value)
      escaped = value.gsub("\\", "\\\\").gsub('"', '\\"').gsub("#", "\\#").gsub("\n", "\\n").gsub("\r", "\\r").gsub("\t", "\\t")
      "\"#{escaped}\""
    end
    private_class_method :literal_string
  end
end
