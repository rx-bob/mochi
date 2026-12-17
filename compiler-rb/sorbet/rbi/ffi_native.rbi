# The tree-sitter functions are attached dynamically by FFI in bindings.rb.
module Mochi
  module TreeSitter
    module Native
      def self.ts_parser_new; end
      def self.ts_parser_delete(parser); end
      def self.ts_parser_set_language(parser, language); end
      def self.ts_parser_parse_string(parser, old_tree, source, length); end
      def self.ts_tree_root_node(tree); end
      def self.ts_tree_delete(tree); end
      def self.ts_node_type(node); end
      def self.ts_node_is_null(node); end
      def self.ts_node_child_count(node); end
      def self.ts_node_named_child_count(node); end
      def self.ts_node_child(node, index); end
      def self.ts_node_named_child(node, index); end
      def self.ts_node_child_by_field_name(node, name, length); end
      def self.ts_node_start_byte(node); end
      def self.ts_node_end_byte(node); end
      def self.ts_node_has_error(node); end
      def self.ts_node_is_missing(node); end
      def self.ts_node_start_point(node); end
      def self.ts_node_end_point(node); end
      def self.ts_node_string(node); end
      def self.tree_sitter_ruby; end
      def self.free(pointer); end
      def self.pointer_for(source); end
      def self.null_pointer; end
    end
  end
end
