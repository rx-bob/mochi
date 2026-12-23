# typed: strict

require "sorbet-runtime"
require_relative "computed_source"
require_relative "../tree-sitter/ruby_parser"

module Mochi
  class GvmSourcePreparer
    extend T::Sig
    STATIC_IMPORTS = T.let(%w[require require_relative].freeze, T::Array[String])

    sig { params(source: String, path: String, line_offset: Integer).void }
    def self.validate_control_flow!(source, path, line_offset = 1)
      parser = TreeSitter::RubyParser.new
      tree = parser.parse(source)
      reject_redo(tree.root_node, path, line_offset)
    ensure
      tree&.close
      parser&.close
    end

    sig { params(source: String, path: String, line_offset: Integer).returns(String) }
    def self.strip_class_ivars(source, path = "(component)", line_offset = 1)
      if RUBY_ENGINE == "spinel"
        strip_class_ivars_spinel(source, path, line_offset)
      else
        strip_class_ivars_ast(source, path, line_offset)
      end
    end

    sig { params(source: String, path: String, line_offset: Integer).returns(String) }
    def self.strip_class_ivars_spinel(source, path = "(component)", line_offset = 1)
      prepared = ComputedSource.prepare(source, path, line_offset)
      raw = Prism::Bridge.mochi_prism_gvm_prepare_blanked(prepared, prepared.bytesize)
      if raw.start_with?("REDO\t")
        line = raw.byteslice(5, raw.bytesize - 5).to_i
        raise "#{path}:#{line + line_offset}: unsupported redo"
      end
      raw.byteslice(3, raw.bytesize - 3).to_s
    end

    sig { params(source: String, path: String, line_offset: Integer).returns(String) }
    def self.strip_class_ivars_ast(source, path = "(component)", line_offset = 1)
      source = ComputedSource.prepare(source, path, line_offset)
      parser = TreeSitter::RubyParser.new
      tree = parser.parse(source)
      ranges = T.let([], T::Array[[Integer, Integer]])
      root = tree.root_node
      root.each_named_child do |node|
        ranges << [node.start_byte, node.end_byte] if static_import?(node)
      end
      collect_metadata_ranges(root, ranges)
      blank_ranges(source, ranges)
    ensure
      tree&.close
      parser&.close
    end

    sig { params(source: String, path: String, line_offset: Integer).returns(String) }
    def self.prepare_and_validate(source, path = "(component)", line_offset = 1)
      if RUBY_ENGINE == "spinel"
        strip_class_ivars_spinel(source, path, line_offset)
      else
        prepared = strip_class_ivars_ast(source, path, line_offset)
        validate_control_flow!(prepared, path, line_offset)
        prepared
      end
    end

    private

    sig { params(node: TreeSitter::Node, path: String, line_offset: Integer).void }
    def self.reject_redo(node, path, line_offset)
      raise "#{path}:#{node.start_point.row + line_offset}: unsupported redo" if node.type == "redo"
      node.each_named_child { |child| reject_redo(child, path, line_offset) }
    end

    sig { params(node: TreeSitter::Node, ranges: T::Array[[Integer, Integer]]).void }
    def self.collect_metadata_ranges(node, ranges)
      if %w[class module].include?(node.type)
        body = node.child_by_field_name("body")
        if body
          if class_metadata_statement?(body)
            ranges << [body.start_byte, body.end_byte]
          else
            body.each_named_child do |child|
              ranges << [child.start_byte, child.end_byte] if class_metadata_statement?(child)
            end
          end
        end
      end
      node.each_named_child { |child| collect_metadata_ranges(child, ranges) }
    end

    sig { params(node: TreeSitter::Node).returns(T::Boolean) }
    def self.class_metadata_statement?(node)
      return true if node.type == "instance_variable"
      return true if metadata_declaration?(node)
      return false unless node.type == "assignment"
      left = node.child_by_field_name("left")
      !left.nil? && left.type == "instance_variable"
    end

    sig { params(node: TreeSitter::Node).returns(T::Boolean) }
    def self.metadata_declaration?(node)
      return false unless %w[call command].include?(node.type)
      return false if node.child_by_field_name("receiver")
      method = node.child_by_field_name(node.type == "call" ? "method" : "name")
      return false unless method
      %w[prop event].include?(method.text)
    end

    sig { params(node: TreeSitter::Node).returns(T::Boolean) }
    def self.static_import?(node)
      return false unless %w[call command].include?(node.type)
      return false if node.child_by_field_name("receiver")
      method = node.child_by_field_name(node.type == "call" ? "method" : "name")
      return false unless method && STATIC_IMPORTS.include?(method.text)
      arguments = node.child_by_field_name("arguments")
      return false unless arguments
      children = T.let([], T::Array[TreeSitter::Node])
      arguments.each_named_child { |child| children << child }
      return false unless children.length == 1 && T.must(children.first).type == "string"
      literal = T.let(true, T::Boolean)
      T.must(children.first).each_named_child { |child| literal = false if child.type == "interpolation" }
      literal
    end

    sig { params(source: String, ranges: T::Array[[Integer, Integer]]).returns(String) }
    def self.blank_ranges(source, ranges)
      return source if ranges.empty?
      output = String.new(encoding: source.encoding)
      cursor = 0
      ranges.sort_by(&:first).each do |start_byte, end_byte|
        next if end_byte <= cursor
        output << source.byteslice(cursor, [start_byte - cursor, 0].max).to_s if start_byte > cursor
        slice_start = [start_byte, cursor].max
        source.byteslice(slice_start, [end_byte - slice_start, 0].max).to_s.each_byte do |byte|
          output << (byte == 10 ? "\n" : " ")
        end
        cursor = end_byte
      end
      output << source.byteslice(cursor, [source.bytesize - cursor, 0].max).to_s if cursor < source.bytesize
      output
    end
  end
end
