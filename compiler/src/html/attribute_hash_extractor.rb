# typed: true

require "sorbet-runtime"
require_relative "attribute_scope_mask"
require_relative "template_attributes"
require_relative "template_expression"

module Mochi
  class ExtractedAttributeHash
    extend T::Sig
    attr_reader :id, :original_string, :attribute_name
    sig { params(id: Integer, original_string: String, attribute_name: String).void }
    def initialize(id, original_string, attribute_name); @id, @original_string, @attribute_name = id, original_string, attribute_name; end
  end

  class AttributeHashResult
    extend T::Sig
    attr_reader :html, :hashes
    sig { params(html: String, hashes: T::Array[ExtractedAttributeHash]).void }
    def initialize(html, hashes); @html, @hashes = html, hashes; end
  end

  class AttributeHashExtractor
    extend T::Sig
    sig { params(html: String, parser: TemplateExpressionParser).returns(AttributeHashResult) }
    def self.process(html, parser = TemplateExpressionParser.new)
      hashes = T.let([], T::Array[ExtractedAttributeHash])
      return AttributeHashResult.new(html, hashes) unless html.include?("{{")
      protected_html, each_blocks = AttributeScopeMask.protect(html)
      replacements = {}
      TemplateAttributes.scan(protected_html).each do |attribute|
        value = attribute.value(protected_html)
        changed = T.let(false, T::Boolean)
        output = +""
        i = 0
        while i < value.bytesize
          if value.getbyte(i) == 123 && (close = TemplateExpressionParser.matching_brace(value, i))
            token = value.byteslice(i, [close - i + 1, 0].max).to_s
            if token.start_with?("{{") && token.end_with?("}}") && (attribute.quote.nil? || parser.hash_literal_intent?(token[1...-1].to_s))
              parser.validate_source!(token[1...-1].to_s, "attribute hash")
              id = hashes.length
              hashes << ExtractedAttributeHash.new(id, token, attribute.name)
              output << "{__mochi_attr_hash_#{id}}"
              changed = true
            else
              output << token
            end
            i = close + 1
          else
            output << value.byteslice(i, 1).to_s
            i += 1
          end
        end
        next unless changed
        quote = attribute.quote ? attribute.quote.chr : '"'
        replacements[attribute.start] = %(#{attribute.name}=#{quote}#{output}#{quote})
      end
      AttributeHashResult.new(AttributeScopeMask.restore(TemplateAttributes.rewrite(protected_html, replacements), each_blocks), hashes)
    end
  end
end
