# Spinel FFI DSL and compat_rt.c declarations for Sorbet checking.
class Module
  def ffi_func(name, args, ret, **opts); end
end

module Mochi
  module MrbcBridge
    def self.mochi_mrbc_compile_to_chi(source, source_len, source_name, output_path, verify); end
    def self.mochi_mrbc_last_error; end
    def self.mochi_mrbc_ensure_init; end
    def self.mochi_mrbc_batch_reset; end
    def self.mochi_mrbc_batch_add(source, source_len, source_name, output_path, prepare_gvm); end
    def self.mochi_mrbc_batch_run(max_workers, verify); end
    def self.mochi_mrbc_batch_start(max_workers, verify); end
    def self.mochi_mrbc_batch_wait; end
    def self.mochi_mrbc_batch_error_index; end
    def self.mochi_mrbc_batch_error_code; end
    def self.mochi_mrbc_batch_error_msg; end
  end

  module GooseHtmlBridge
    def self.mochi_goose_html_parse_and_serialize(html, len); end
    def self.mochi_goose_html_escape_text(s, len); end
    def self.mochi_goose_html_escape_attribute(s, len); end
    def self.mochi_goose_html_decode_entities(s, len); end
    def self.mochi_goose_html_extract_bindings(html, html_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len); end
    def self.mochi_goose_html_anchor_paths(html, html_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len, kind); end
    def self.mochi_goose_html_context_for_marker(tpl, tpl_len, marker, marker_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len); end
    def self.mochi_goose_html_place_events(tpl, tpl_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len, spec, spec_len); end
    def self.mochi_goose_html_defer_svg(tpl, tpl_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len, spec, spec_len); end
    def self.mochi_goose_tpl_escape_literal_braces(s, len); end
    def self.mochi_goose_tpl_html_safe(s, len); end
    def self.mochi_goose_tpl_scan_attrs(s, len); end
    def self.mochi_goose_tpl_placeholder_end(s, len, start); end
    def self.mochi_goose_html_classify_slots(tpl, tpl_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len); end
    def self.mochi_goose_html_defer_row_svg(tpl, tpl_len, ctx_tag, ctx_tag_len, ctx_ns, ctx_ns_len); end
  end

  module FileOpsBridge
    def self.mochi_write_file_raw(path, data, len); end
    def self.mochi_write_files_batch_reset; end
    def self.mochi_write_files_batch_add(path, data, len); end
    def self.mochi_write_files_batch_run(max_threads); end
    def self.mochi_read_files_batch_reset; end
    def self.mochi_read_files_batch_add(path); end
    def self.mochi_read_files_batch_run(max_threads); end
    def self.mochi_read_files_batch_get(idx); end
    def self.mochi_read_files_batch_ok(idx); end
    def self.mochi_fork_proc; end
    def self.mochi_child_exit(code); end
    def self.mochi_wait_proc(pid); end
    def self.mochi_shm_alloc(bytes); end
    def self.mochi_shm_free(ptr, bytes); end
    def self.mochi_shm_write_str(ptr, cap, offset, data, len); end
    def self.mochi_shm_write_u32(ptr, offset, value); end
    def self.mochi_shm_read_u32(ptr, offset); end
    def self.mochi_shm_read_cstr(ptr, offset); end
    def self.mochi_clone_file(src, dst); end
    def self.mochi_check_wasm_magic(path); end
  end

  module Compat
    module SocketBridge
      def self.mochi_tcp_listen(host, port); end
      def self.mochi_tcp_addr_family(fd); end
      def self.mochi_tcp_addr_port(fd); end
      def self.mochi_tcp_addr_ip(fd); end
      def self.mochi_tcp_accept(fd); end
      def self.mochi_tcp_read_line(fd); end
      def self.mochi_tcp_write_all(fd, data, len); end
      def self.mochi_tcp_close(fd); end
      def self.mochi_compat_last_errno; end
      def self.mochi_compat_strerror(err); end
      def self.mochi_cstr_copy(ptr); end
      def self.mochi_free_ptr(ptr); end
    end
  end
end

module Prism
  module Bridge
    def self.mochi_prism_validate_supported_ruby(tree_ptr); end
    def self.mochi_prism_extract_imports(source, len); end
    def self.mochi_prism_extract_imports_from_tree(tree_ptr); end
    def self.mochi_prism_extract_symbols(source, len); end
    def self.mochi_prism_extract_imports_and_symbols(source, len); end
    def self.mochi_prism_extract_imports_and_symbols_from_tree(tree_ptr); end
    def self.mochi_prism_validate_expr(source, len); end
    def self.mochi_prism_gvm_prepare(source, len); end
    def self.mochi_prism_gvm_prepare_blanked(source, len); end
    def self.mochi_prism_find_class_end(source, len, class_name); end
  end
end
