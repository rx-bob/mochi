// Exported C ABI entrypoints for Mochi's Goose HTML/Template engine.
namespace mochi_html;

import.html_dom;
import.template_ops;

export fn mochi_gs_html_parse_and_serialize(html: const u8[:]) -> const u8[:] {
    return op_parse_and_serialize(html);
}

export fn mochi_gs_html_escape_text(s: const u8[:]) -> const u8[:] {
    return op_escape_text(s);
}

export fn mochi_gs_html_escape_attribute(s: const u8[:]) -> const u8[:] {
    return op_escape_attribute(s);
}

export fn mochi_gs_html_decode_entities(s: const u8[:]) -> const u8[:] {
    return op_decode_entities(s);
}

export fn mochi_gs_html_extract_bindings(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    return op_extract_bindings(html, ctx_tag, ctx_ns);
}

export fn mochi_gs_html_anchor_paths(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], kind: i64) -> const u8[:] {
    return op_anchor_paths(html, ctx_tag, ctx_ns, kind);
}

export fn mochi_gs_html_context_for_marker(template: const u8[:], marker: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    return op_context_for_marker(template, marker, ctx_tag, ctx_ns);
}

export fn mochi_gs_html_place_events(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], spec: const u8[:]) -> const u8[:] {
    return op_place_events(template, ctx_tag, ctx_ns, spec);
}

export fn mochi_gs_html_defer_svg(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], spec: const u8[:]) -> const u8[:] {
    return op_defer_svg(template, ctx_tag, ctx_ns, spec);
}

export fn mochi_gs_tpl_escape_literal_braces(text: const u8[:]) -> const u8[:] {
    return tpl_escape_literal_braces(text);
}

export fn mochi_gs_tpl_html_safe(text: const u8[:]) -> const u8[:] {
    return tpl_html_safe(text);
}

export fn mochi_gs_tpl_scan_attrs(html: const u8[:]) -> const u8[:] {
    return tpl_scan_attrs(html);
}

export fn mochi_gs_tpl_placeholder_end(text: const u8[:], start: i64) -> i64 {
    return tpl_placeholder_end(text, start);
}

export fn mochi_gs_html_classify_slots(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    return op_classify_slots(template, ctx_tag, ctx_ns);
}

export fn mochi_gs_html_defer_row_svg(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    return op_defer_row_svg(template, ctx_tag, ctx_ns);
}
