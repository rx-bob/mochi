# typed: strict

module Mochi
  if RUBY_ENGINE == "spinel"
    module GooseHtmlBridge
      ffi_func :mochi_goose_html_parse_and_serialize, [:binstr, :size_t], :str
      ffi_func :mochi_goose_html_escape_text, [:binstr, :size_t], :str
      ffi_func :mochi_goose_html_escape_attribute, [:binstr, :size_t], :str
      ffi_func :mochi_goose_html_decode_entities, [:binstr, :size_t], :str
      ffi_func :mochi_goose_html_extract_bindings, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
      ffi_func :mochi_goose_html_anchor_paths, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t, :int], :str
      ffi_func :mochi_goose_html_context_for_marker, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
      ffi_func :mochi_goose_html_place_events, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
      ffi_func :mochi_goose_html_defer_svg, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
      ffi_func :mochi_goose_tpl_escape_literal_braces, [:binstr, :size_t], :str
      ffi_func :mochi_goose_tpl_html_safe, [:binstr, :size_t], :str
      ffi_func :mochi_goose_tpl_scan_attrs, [:binstr, :size_t], :str
      ffi_func :mochi_goose_tpl_placeholder_end, [:binstr, :size_t, :int], :int
      ffi_func :mochi_goose_html_classify_slots, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
      ffi_func :mochi_goose_html_defer_row_svg, [:binstr, :size_t, :binstr, :size_t, :binstr, :size_t], :str
    end

    module FileOpsBridge
      ffi_func :mochi_write_file_raw, [:str, :binstr, :size_t], :int
      ffi_func :mochi_write_files_batch_reset, [], :void
      ffi_func :mochi_write_files_batch_add, [:str, :binstr, :size_t], :int
      ffi_func :mochi_write_files_batch_run, [:int], :int
      ffi_func :mochi_read_files_batch_reset, [], :void
      ffi_func :mochi_read_files_batch_add, [:str], :int
      ffi_func :mochi_read_files_batch_run, [:int], :int
      ffi_func :mochi_read_files_batch_get, [:int], :str
      ffi_func :mochi_read_files_batch_ok, [:int], :int
      ffi_func :mochi_fork_proc, [], :int
      ffi_func :mochi_child_exit, [:int], :void
      ffi_func :mochi_wait_proc, [:int], :int
      ffi_func :mochi_shm_alloc, [:size_t], :ptr
      ffi_func :mochi_shm_free, [:ptr, :size_t], :void
      ffi_func :mochi_shm_write_str, [:ptr, :size_t, :size_t, :binstr, :size_t], :int
      ffi_func :mochi_shm_write_u32, [:ptr, :size_t, :int], :int
      ffi_func :mochi_shm_read_u32, [:ptr, :size_t], :int
      ffi_func :mochi_shm_read_cstr, [:ptr, :size_t], :str
      ffi_func :mochi_clone_file, [:str, :str], :int
      ffi_func :mochi_check_wasm_magic, [:str], :int
    end
  end
end
