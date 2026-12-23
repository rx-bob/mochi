# typed: true

require "sorbet-runtime"
require_relative "each_processor"

module Mochi
  class AttributeScopeMask
    extend T::Sig
    START = "\uE100"
    END_MARKER = "\uE101"

    sig { params(html: String).returns([String, T::Array[String]]) }
    def self.protect(html)
      return [html, []] unless html.include?("{each ")
      roots = EachProcessor.roots(EachProcessor.extract_each_blocks(html))
      return [html, []] if roots.empty?
      result = html.dup
      saved = []
      roots.sort_by(&:start_pos).reverse_each do |block|
        index = saved.length
        saved << html[block.start_pos...block.end_pos].to_s
        result = EachProcessor.replace_range(result, block.start_pos, block.end_pos, "#{START}#{index}#{END_MARKER}")
      end
      [result, saved]
    end

    sig { params(html: String, saved: T::Array[String]).returns(String) }
    def self.restore(html, saved)
      saved.each_with_index.reduce(html) { |result, (block, index)| result.gsub("#{START}#{index}#{END_MARKER}", block) }
    end
  end
end
