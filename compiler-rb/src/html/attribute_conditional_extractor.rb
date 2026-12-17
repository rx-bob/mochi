# typed: true

require "sorbet-runtime"
require_relative "attribute_scope_mask"
require_relative "template_attributes"
require_relative "template_expression"

module Mochi
  class ExtractedAttributeConditional
    extend T::Sig
    attr_reader :id, :original_string, :attribute_name
    sig { params(id: Integer, original_string: String, attribute_name: String).void }
    def initialize(id, original_string, attribute_name); @id, @original_string, @attribute_name = id, original_string, attribute_name; end
  end

  class AttributeConditionalResult
    extend T::Sig
    attr_reader :html, :conditionals
    sig { params(html: String, conditionals: T::Array[ExtractedAttributeConditional]).void }
    def initialize(html, conditionals); @html, @conditionals = html, conditionals; end
  end

  class AttributeConditionalExtractor
    extend T::Sig
    sig { params(html: String, parser: TemplateExpressionParser).returns(AttributeConditionalResult) }
    def self.process(html, parser = TemplateExpressionParser.new)
      conditionals = T.let([], T::Array[ExtractedAttributeConditional])
      return AttributeConditionalResult.new(html, conditionals) unless html.include?("{if ") || html.include?("{unless ")
      protected_html, each_blocks = AttributeScopeMask.protect(html)
      replacements = {}
      TemplateAttributes.scan(protected_html).each do |attribute|
        value = attribute.value(protected_html)
        expressions = parser.scan(value, "attribute", validate: false)
        next unless expressions.any? { |expression| expression.source.start_with?("if ") || expression.source.start_with?("unless ") }
        expressions.each do |expression|
          source = expression.source
          next if source == "else" || source == "end"
          source = source.sub(/\A(?:if|elsif|unless)\s+/, "")
          parser.validate_source!(source, "attribute")
        end
        id = conditionals.length
        conditionals << ExtractedAttributeConditional.new(id, value, attribute.name)
        quote = attribute.quote ? attribute.quote.chr : '"'
        replacements[attribute.start] = %(#{attribute.name}=#{quote}{__mochi_attr_cond_#{id}}#{quote})
      end
      AttributeConditionalResult.new(AttributeScopeMask.restore(TemplateAttributes.rewrite(protected_html, replacements), each_blocks), conditionals)
    end
  end
end
