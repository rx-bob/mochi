/*
 * Thin C adapter bridging Spinel's ffi_func ABI to Mochi's Goose HTML/Template library
 * (compiler/goose/mochi_html.goose).
 */
#include "mochi_html.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define MOCHI_GS_TLS _Thread_local
#else
#define MOCHI_GS_TLS
#endif

static int g_goose_started = 0;
static MOCHI_GS_TLS char *g_gs_ret = NULL;
static MOCHI_GS_TLS size_t g_gs_ret_cap = 0;

static void ensure_goose_init(void) {
    if (!g_goose_started) {
        g_goose_started = 1;
        goose_init(0, NULL);
    }
}

static sl_u8 make_slice(const char *ptr, size_t len) {
    sl_u8 s;
    s.data = (uint8_t *)(ptr ? ptr : "");
    s.len = (int64_t)len;
    return s;
}

static const char *copy_out(const uint8_t *ptr, gs_i64 len) {
    size_t n = (len > 0 && ptr) ? (size_t)len : 0;
    if (n + 1 > g_gs_ret_cap) {
        size_t nc = g_gs_ret_cap ? g_gs_ret_cap * 2 : 4096;
        while (nc < n + 1) nc *= 2;
        char *next = (char *)realloc(g_gs_ret, nc);
        if (!next) return "";
        g_gs_ret = next;
        g_gs_ret_cap = nc;
    }
    if (n > 0) memcpy(g_gs_ret, ptr, n);
    g_gs_ret[n] = '\0';
    return g_gs_ret;
}

const char *mochi_goose_html_parse_and_serialize(const char *html, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_parse_and_serialize(make_slice(html, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_html_escape_text(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_escape_text(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_html_escape_attribute(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_escape_attribute(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_html_decode_entities(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_decode_entities(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_html_extract_bindings(
    const char *html, size_t html_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_extract_bindings(
        make_slice(html, html_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_html_anchor_paths(
    const char *html, size_t html_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len,
    int kind
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_anchor_paths(
        make_slice(html, html_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        (gs_i64)kind,
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_html_context_for_marker(
    const char *tpl, size_t tpl_len,
    const char *marker, size_t marker_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_context_for_marker(
        make_slice(tpl, tpl_len),
        make_slice(marker, marker_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_html_place_events(
    const char *tpl, size_t tpl_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len,
    const char *spec, size_t spec_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_place_events(
        make_slice(tpl, tpl_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        make_slice(spec, spec_len),
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_html_defer_svg(
    const char *tpl, size_t tpl_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len,
    const char *spec, size_t spec_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_defer_svg(
        make_slice(tpl, tpl_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        make_slice(spec, spec_len),
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_tpl_escape_literal_braces(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_tpl_escape_literal_braces(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_tpl_html_safe(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_tpl_html_safe(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

const char *mochi_goose_tpl_scan_attrs(const char *s, size_t len) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_tpl_scan_attrs(make_slice(s, len), &olen);
    return copy_out(p, olen);
}

int mochi_goose_tpl_placeholder_end(const char *s, size_t len, int start) {
    ensure_goose_init();
    return (int)mochi_gs_tpl_placeholder_end(make_slice(s, len), (gs_i64)start);
}

const char *mochi_goose_html_classify_slots(
    const char *tpl, size_t tpl_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_classify_slots(
        make_slice(tpl, tpl_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        &olen
    );
    return copy_out(p, olen);
}

const char *mochi_goose_html_defer_row_svg(
    const char *tpl, size_t tpl_len,
    const char *ctx_tag, size_t ctx_tag_len,
    const char *ctx_ns, size_t ctx_ns_len
) {
    ensure_goose_init();
    gs_i64 olen = 0;
    const uint8_t *p = mochi_gs_html_defer_row_svg(
        make_slice(tpl, tpl_len),
        make_slice(ctx_tag, ctx_tag_len),
        make_slice(ctx_ns, ctx_ns_len),
        &olen
    );
    return copy_out(p, olen);
}
