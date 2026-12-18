# typed: true

require "sorbet-runtime"
require_relative "event_argument"
require_relative "template_expression"
require_relative "template_attributes"

module Mochi
  class EventArgumentExtractor
    extend T::Sig
    EVENT_NAME = T.let(/\Aon:?[a-z][a-z0-9_-]*(?:\.[a-z][a-z0-9_-]*)*\z/, Regexp)

    sig { params(html: String, locator: T.nilable(TemplateSourceLocator), parser: T.nilable(TemplateExpressionParser)).returns(String) }
    def self.process(html, locator = nil, parser = nil)
      rewritten, = rewrite(html, locator, parser) { |call| render_event_attribute(call) }
      rewritten
    end

    sig { params(html: String, locator: T.nilable(TemplateSourceLocator), parser: T.nilable(TemplateExpressionParser), replacement: T.proc.params(call: EventCall).returns(String)).returns([String, T::Array[EventCall]]) }
    def self.rewrite(html, locator = nil, parser = nil, &replacement)
      expression_parser = parser || TemplateExpressionParser.new(locator)
      calls = T.let([], T::Array[EventCall])
      replacements = T.let({}, T::Hash[Integer, String])
      TemplateAttributes.scan(html).each do |attribute|
        event_name = attribute.name.downcase
        value = attribute.value(html).strip
        validate_component_binding!(attribute, html, expression_parser) if event_name.start_with?("on:")
        next unless EVENT_NAME.match?(event_name)
        expressions = expression_parser.scan(value, "event", validate: false)
        next unless expressions.length == 1 && T.must(expressions.first).full_text(value) == value
        content = T.must(expressions.first).source
        method_name, arguments = expression_parser.parse_call(content)
        validate_arguments(expression_parser, arguments)
        call = EventCall.new(event_name, method_name, arguments, locator&.locate(content))
        validate_modifiers(call)
        calls << call
        replacements[attribute.start] = replacement.call(call)
      end
      [TemplateAttributes.rewrite(html, replacements), calls]
    end

    sig { params(call: EventCall).returns(String) }
    def self.render_event_attribute(call)
      output = %(#{call.event_name}="{#{call.method_name}}")
      unless call.arguments.empty?
        descriptors = call.arguments.map { |argument| EventArgumentDescriptor.parse(argument) }
        json = EventArgumentDescriptor.array_json(descriptors)
          .gsub("&", "&amp;").gsub('"', "&quot;").gsub("<", "&lt;")
          .gsub(">", "&gt;").gsub("{", "&#123;").gsub("}", "&#125;")
        output += %( data-mochi-args-#{call.event}="#{json}")
      end
      output += %( data-mochi-modifiers-#{call.event}="#{call.modifiers.join(",")}") unless call.modifiers.empty?
      output
    end
    private_class_method :render_event_attribute

    sig { params(attribute: TemplateAttribute, html: String, parser: TemplateExpressionParser).void }
    def self.validate_component_binding!(attribute, html, parser)
      value = attribute.value(html).strip
      expressions = parser.scan(value, "event", validate: false)
      valid = EVENT_NAME.match?(attribute.name.downcase) && expressions.length == 1 &&
        T.must(expressions.first).full_text(value) == value
      valid &&= !parser.parse_call(T.must(expressions.first).source).first.empty?
      return if valid
      span = parser.locator&.locate(attribute.name)
      raise TemplateExpressionError.new(
        "invalid child event binding #{attribute.name.inspect}=#{attribute.value(html).inspect}; expected one braced handler, for example on:action=\"{handle($event)}\"",
        span
      )
    end
    private_class_method :validate_component_binding!

    sig { params(call: EventCall).void }
    def self.validate_modifiers(call)
      unknown = call.modifiers.reject { |modifier| EventCall::MODIFIERS.include?(modifier) }
      unless unknown.empty?
        raise TemplateExpressionError.new("unknown event modifier #{unknown.first.inspect} on #{call.event_name.inspect}; expected #{EventCall::MODIFIERS.join(', ')}", call.span)
      end
      if call.modifiers.uniq.length != call.modifiers.length
        raise TemplateExpressionError.new("duplicate event modifier on #{call.event_name.inspect}", call.span)
      end
    end
    private_class_method :validate_modifiers

    sig { params(parser: TemplateExpressionParser, arguments: T::Array[String]).void }
    def self.validate_arguments(parser, arguments)
      arguments.each do |argument|
        next if %w[$event event $element element].include?(argument)
        parser.validate_source!(argument, "event argument")
      end
    end
    private_class_method :validate_arguments
  end
end
