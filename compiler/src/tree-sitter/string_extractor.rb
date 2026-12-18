# typed: strict

require "sorbet-runtime"
require_relative "ruby_parser"

module Mochi
  module TreeSitter
    class StringExtractor
      extend T::Sig

      sig { params(body: T::Array[String], name: String).returns(String) }
      def self.extract_raw_string_from_def_body(body, name)
        name
        parser = RubyParser.new
        tree = parser.parse(body.join("\n"))
        method_node = find_method_node(tree.root_node)
        result = method_node ? extract_string_from_method_node(method_node) : nil
        tree.close
        parser.close
        result || extract_from_fallback(body)
      ensure
        tree&.close
        parser&.close
      end

      sig { params(method_node: Node).returns(T.nilable(String)) }
      def self.extract_string_from_method_node(method_node)
        return nil unless method_node.type == "method"
        body = method_node.child_by_field_name("body")
        string_node = body && find_string_in_body(body)
        string_node && extract_string_content(string_node)
      end

      sig { params(string_node: Node).returns(T.nilable(T::Array[Integer])) }
      def self.string_content_range(string_node)
        content_range(string_node)
      end

      sig { params(method_node: Node).returns(T.nilable(Node)) }
      def self.string_node_from_method_node(method_node)
        return nil unless method_node.type == "method"
        body = method_node.child_by_field_name("body")
        body && find_string_in_body(body)
      end

      sig { params(method_node: Node).returns(T.nilable(T::Array[Integer])) }
      def self.template_content_range(method_node)
        node = string_node_from_method_node(method_node)
        node && content_range(node)
      end

      sig { params(method_node: Node).returns(T.untyped) }
      def self.template_content_info(method_node)
        node = string_node_from_method_node(method_node)
        return nil unless node
        range = content_range(node)
        return nil unless range
        [range[0], range[1], single_quoted_literal?(method_node, node)]
      end

      sig { params(method_node: Node).returns(T.nilable(T::Array[Integer])) }
      def self.string_source_range(method_node)
        node = string_node_from_method_node(method_node)
        return nil unless node
        return [node.start_byte, node.end_byte] if node.type.start_with?("heredoc")
        content_range(node)
      end

      sig { params(string_node: Node).returns(T.nilable(T::Array[Integer])) }
      def self.content_range(string_node)
        text = string_node.text
        start_byte = string_node.start_byte
        end_byte = string_node.end_byte

        if text.start_with?("%Q") || text.start_with?("%q")
          return nil if text.bytesize < 4
          delimiter = text.getbyte(2)
          closing = closing_delimiter(T.must(delimiter))
          return [start_byte + 3, end_byte - 1] if text.getbyte(text.bytesize - 1) == closing
        elsif text.start_with?("%") && text.bytesize >= 3 && bare_percent_literal?(text)
          delimiter = text.getbyte(1)
          closing = closing_delimiter(T.must(delimiter))
          return [start_byte + 2, end_byte - 1] if text.getbyte(text.bytesize - 1) == closing
        elsif text.start_with?("\"") || text.start_with?("'")
          return [start_byte + 1, end_byte - 1]
        elsif string_node.type.start_with?("heredoc")
          content = first_heredoc_content(string_node)
          return [content.start_byte, content.end_byte] if content
        end
        nil
      end
      private_class_method :content_range

      sig { params(method_node: Node, string_node: Node).returns(T::Boolean) }
      def self.single_quoted_literal?(method_node, string_node)
        text = string_node.text
        return true if text.start_with?("'") || text.start_with?("%q")
        return false unless string_node.type.start_with?("heredoc")
        beginning = heredoc_beginning(method_node)
        beginning ? beginning.text.include?("'") : false
      end
      private_class_method :single_quoted_literal?

      sig { params(delimiter: Integer).returns(Integer) }
      def self.closing_delimiter(delimiter)
        {123 => 125, 91 => 93, 40 => 41, 60 => 62}.fetch(delimiter, delimiter)
      end
      private_class_method :closing_delimiter

      sig { params(text: String).returns(T::Boolean) }
      def self.bare_percent_literal?(text)
        delimiter = text.getbyte(1) || 0
        !((65..90).cover?(delimiter) || (97..122).cover?(delimiter) || (48..57).cover?(delimiter) || delimiter == 32)
      end
      private_class_method :bare_percent_literal?

      sig { params(node: Node).returns(T.nilable(Node)) }
      def self.heredoc_beginning(node)
        return node if node.type == "heredoc_beginning"
        node.each_named_child do |child|
          result = heredoc_beginning(child)
          return result if result
        end
        nil
      end
      private_class_method :heredoc_beginning

      sig { params(node: Node).returns(T.nilable(Node)) }
      def self.first_heredoc_content(node)
        return node if node.type == "heredoc_content"
        node.each_named_child do |child|
          result = first_heredoc_content(child)
          return result if result
        end
        nil
      end
      private_class_method :first_heredoc_content

      sig { params(node: Node).returns(T.nilable(Node)) }
      def self.find_method_node(node)
        return node if node.type == "method"
        node.each_named_child do |child|
          found = find_method_node(child)
          return found if found
        end
        nil
      end
      private_class_method :find_method_node

      sig { params(body_node: Node).returns(T.nilable(Node)) }
      def self.find_string_in_body(body_node)
        if body_node.named_child_count == 1
          child = body_node.named_child(0)
          case child.type
          when "string", "heredoc_body", "array"
            return child
          when "return"
            found = find_first_string_node(child)
            return found if found
          when "call"
            receiver = child.child_by_field_name("receiver")
            found = find_first_string_node(receiver) if receiver
            return found if found
          end
        end
        find_first_string_node(body_node)
      end
      private_class_method :find_string_in_body

      sig { params(node: Node).returns(T.nilable(Node)) }
      def self.find_first_string_node(node)
        return node if node.type == "string" || %w[heredoc_body heredoc_content].include?(node.type)
        node.each_named_child do |child|
          result = find_first_string_node(child)
          return result if result
        end
        nil
      end
      private_class_method :find_first_string_node

      sig { params(node: Node).returns(String) }
      def self.extract_string_content(node)
        return node.text if %w[heredoc_body array].include?(node.type)
        return node.text unless node.type == "string"

        percent_string = node.text.start_with?("%Q{") || node.text.start_with?("%q{")
        parts = T.let([], T::Array[String])
        node.each_child do |child|
          parts << child.text if %w[string_content interpolation escape_sequence].include?(child.type)
        end
        return strip_quote_delimiters(node.text) if parts.empty?
        joined = parts.join
        percent_string ? normalize_whitespace(joined.strip) : joined
      end
      private_class_method :extract_string_content

      sig { params(text: String).returns(String) }
      def self.normalize_whitespace(text)
        text.gsub("  ", " ")
      end
      private_class_method :normalize_whitespace

      sig { params(text: String).returns(String) }
      def self.strip_quote_delimiters(text)
        if text.start_with?("%Q{") && text.end_with?("}")
          normalize_whitespace(text[3...-1].to_s.strip)
        elsif text.start_with?("%q{") && text.end_with?("}")
          normalize_whitespace(text[3...-1].to_s.strip)
        elsif text.start_with?("\"") && text.end_with?("\"")
          text[1...-1].to_s
        elsif text.start_with?("'") && text.end_with?("'")
          text[1...-1].to_s
        else
          text
        end
      end
      private_class_method :strip_quote_delimiters

      sig { params(body: T::Array[String]).returns(String) }
      def self.extract_from_fallback(body)
        return "" if body.length < 2
        inner = body[1...-1].to_a.join("\n").strip
        strip_quote_delimiters(inner)
      end
      private_class_method :extract_from_fallback
    end
  end
end
