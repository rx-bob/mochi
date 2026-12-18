# typed: strict

require "sorbet-runtime"
require_relative "../gvm/computed_source"
require_relative "../tree-sitter/property_extractor"
require_relative "../tree-sitter/ruby_parser"

class ComponentTypecheckSource
  extend T::Sig

  sig { params(source: String, file: String).returns(String) }
  def self.prepare(source, file)
    source = Mochi::ComputedSource.prepare(source, file, 1, erase: true)
    parser = Mochi::TreeSitter::RubyParser.new
    tree = parser.parse(source)
    edits = T.let([], T::Array[[Integer, Integer, String]])
    visit(tree.root_node, file, edits)
    edits.sort_by(&:first).reverse_each do |first, last, replacement|
      source = source.byteslice(0, [first, 0].max).to_s + replacement + source.byteslice(last, [source.bytesize - last, 0].max).to_s
    end
    source
  ensure
    tree&.close
    parser&.close
  end

  private

  sig { params(node: Mochi::TreeSitter::Node, file: String, edits: T::Array[[Integer, Integer, String]]).void }
  def self.visit(node, file, edits)
    if node.type == "class" && (body = node.child_by_field_name("body")) &&
      Mochi::TreeSitter::PropertyExtractor.extract_property_from_body(body, "@tag_name")
      props = Mochi::TreeSitter::PropertyExtractor.extract_props_from_class(node, file)
      events = Mochi::TreeSitter::PropertyExtractor.extract_events_from_class(node, file)
      has_emit = T.let(false, T::Boolean)
      body.each_named_child do |child|
        has_emit ||= child.type == "method" && child.child_by_field_name("name")&.text == "emit"
        next unless %w[call command].include?(child.type) && !child.child_by_field_name("receiver")
        method = child.child_by_field_name("method")&.text
        next unless %w[prop event].include?(method)
        arguments = child.child_by_field_name("arguments")
        next unless arguments
        index = -1
        arguments.each_named_child do |argument|
          index += 1
          type_node = if method == "prop" && index == 1
                        argument
                      elsif method == "event" && argument.type == "pair"
                        argument.child_by_field_name("value")
                      end
          if type_node && type_node.type == "constant" && type_node.text == "Boolean"
            edits << [type_node.start_byte, type_node.end_byte, "T::Boolean"]
          end
        end
      end
      shims = T.let([], T::Array[String])
      shims << "def self.prop(name, type, required: false, default: nil); end" unless props.empty?
      shims << "def self.event(name, **payload); end" unless events.empty?
      shims << "def emit(event_name, payload = {}); end" if !events.empty? && !has_emit
      unless shims.empty?
        insertion = [node.end_byte - 3, 0].max
        edits << [insertion, insertion, shims.join("; ") + "; "]
      end
    end
    node.each_named_child { |child| visit(child, file, edits) }
  end
end
