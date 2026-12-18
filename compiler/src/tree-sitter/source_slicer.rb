# typed: strict

require "sorbet-runtime"

module Mochi
  module TreeSitter
    class SourceSlicer
      extend T::Sig

      # Deletes disjoint Tree-sitter byte ranges from the original source.
      sig { params(source: String, ranges: T::Array[T::Array[Integer]]).returns(String) }
      def self.remove_ranges(source, ranges)
        return source if ranges.empty?

        cursor = 0
        output = String.new(encoding: source.encoding)
        ranges.sort_by!(&:first).each do |range|
          start_byte = T.must(range[0])
          end_byte = T.must(range[1])
          next if end_byte <= cursor

          output << (source.byteslice(cursor, start_byte - cursor) || "") if start_byte > cursor
          cursor = end_byte
        end
        output << (source.byteslice(cursor, source.bytesize - cursor) || "") if cursor < source.bytesize
        output
      end
    end
  end
end
