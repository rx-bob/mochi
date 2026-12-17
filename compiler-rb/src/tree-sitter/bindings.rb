# typed: ignore

require "ffi"

module Mochi
  module TreeSitter
    LIBRARY_DIRECTORY = T.let(File.expand_path("../../../fragments/libs", __dir__), String)
    LIBRARY_SUFFIX = T.let(RUBY_PLATFORM.include?("darwin") ? "dylib" : "so", String)

    module Native
      extend FFI::Library
      ffi_lib FFI::Library::LIBC,
        File.join(LIBRARY_DIRECTORY, "libtree-sitter.#{LIBRARY_SUFFIX}"),
        File.join(LIBRARY_DIRECTORY, "libtree-sitter-ruby.#{LIBRARY_SUFFIX}")

      class TSNode < FFI::Struct
        layout :context, [:uint32, 4], :id, :pointer, :tree, :pointer
      end

      class TSPoint < FFI::Struct
        layout :row, :uint32, :column, :uint32
      end

      typedef TSNode.by_value, :ts_node
      typedef TSPoint.by_value, :ts_point

      attach_function :ts_parser_new, [], :pointer
      attach_function :ts_parser_delete, [:pointer], :void
      attach_function :ts_parser_set_language, [:pointer, :pointer], :bool
      attach_function :ts_parser_parse_string, [:pointer, :pointer, :pointer, :uint32], :pointer
      attach_function :ts_tree_root_node, [:pointer], :ts_node
      attach_function :ts_tree_delete, [:pointer], :void
      attach_function :ts_node_type, [:ts_node], :string
      attach_function :ts_node_is_null, [:ts_node], :bool
      attach_function :ts_node_child_count, [:ts_node], :uint32
      attach_function :ts_node_named_child_count, [:ts_node], :uint32
      attach_function :ts_node_child, [:ts_node, :uint32], :ts_node
      attach_function :ts_node_named_child, [:ts_node, :uint32], :ts_node
      attach_function :ts_node_child_by_field_name, [:ts_node, :string, :uint32], :ts_node
      attach_function :ts_node_start_byte, [:ts_node], :uint32
      attach_function :ts_node_end_byte, [:ts_node], :uint32
      attach_function :ts_node_has_error, [:ts_node], :bool
      attach_function :ts_node_is_missing, [:ts_node], :bool
      attach_function :ts_node_start_point, [:ts_node], :ts_point
      attach_function :ts_node_end_point, [:ts_node], :ts_point
      attach_function :ts_node_string, [:ts_node], :pointer
      attach_function :tree_sitter_ruby, [], :pointer
      attach_function :free, [:pointer], :void

      def self.pointer_for(source)
        FFI::MemoryPointer.from_string(source)
      end

      def self.null_pointer
        FFI::Pointer::NULL
      end
    end
  end
end
