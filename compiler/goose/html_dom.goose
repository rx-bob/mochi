// Flat-arena, case-preserving HTML/SVG DOM parser and serializer in Goose.
// Mirrors Mochi::HtmlDom byte-for-byte with zero per-node heap allocations.
namespace mochi_html;

const NODE_DOCUMENT: u8 = 0;
const NODE_ELEMENT: u8 = 1;
const NODE_TEXT: u8 = 2;
const NODE_COMMENT: u8 = 3;

const NS_HTML: u8 = 0;
const NS_SVG: u8 = 1;

struct HtmlAttr {
    name_off: i64,
    name_len: i64,
    val_off: i64,
    val_len: i64,
    is_boolean: bool,
    removed: bool,
    next: i64,
}

struct HtmlNode {
    kind: u8,
    ns: u8,
    name_off: i64,
    name_len: i64,
    text_off: i64,
    text_len: i64,
    parent: i64,
    first_child: i64,
    last_child: i64,
    next_sibling: i64,
    first_attr: i64,
    last_attr: i64,
}

var g_blob: u8[>..] = [];
var g_nodes: HtmlNode[>..] = [];
var g_attrs: HtmlAttr[>..] = [];
var g_stack: i64[>..] = [];
var g_text_buf: u8[>..] = [];
var g_tmp_buf: u8[>..] = [];
var g_out: u8[>..] = [];
var g_meta: u8[>..] = [];
var g_wrap_buf: u8[>..] = [];
var g_path: i64[>..] = [];
var g_ancestors: i64[>..] = [];

fn dom_reset() {
    g_blob.clear();
    g_nodes.clear();
    g_attrs.clear();
    g_stack.clear();
    g_text_buf.clear();
    g_tmp_buf.clear();
    g_out.clear();
    g_meta.clear();
    g_path.clear();
    g_ancestors.clear();
}

fn blob_push_bytes(s: const u8[:]) -> i64 {
    let off = g_blob.len;
    var i: i64 = 0;
    while i < s.len {
        g_blob.push(s[i]);
        i = i + 1;
    }
    return off;
}

fn blob_push_range(s: const u8[:], start: i64, end_idx: i64) -> i64 {
    let off = g_blob.len;
    var i = start;
    while i < end_idx {
        g_blob.push(s[i]);
        i = i + 1;
    }
    return off;
}

fn blob_push_lower_range(s: const u8[:], start: i64, end_idx: i64) -> i64 {
    let off = g_blob.len;
    var i = start;
    while i < end_idx {
        var b = s[i];
        if b >= 65 && b <= 90 {
            b = b + 32;
        }
        g_blob.push(b);
        i = i + 1;
    }
    return off;
}

fn to_lower_byte(b: u8) -> u8 {
    if b >= 65 && b <= 90 {
        return b + 32;
    }
    return b;
}

fn blob_eq_lit(off: i64, len: i64, lit: const u8[:]) -> bool {
    if len != lit.len {
        return false;
    }
    var i: i64 = 0;
    while i < len {
        if g_blob[off + i] != lit[i] {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn blob_eq_lit_ci(off: i64, len: i64, lit: const u8[:]) -> bool {
    if len != lit.len {
        return false;
    }
    var i: i64 = 0;
    while i < len {
        if to_lower_byte(g_blob[off + i]) != to_lower_byte(lit[i]) {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn blob_eq_slice(off: i64, len: i64, s: const u8[:]) -> bool {
    if len != s.len {
        return false;
    }
    var i: i64 = 0;
    while i < len {
        if g_blob[off + i] != s[i] {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn blob_eq_slice_ci(off: i64, len: i64, s: const u8[:]) -> bool {
    if len != s.len {
        return false;
    }
    var i: i64 = 0;
    while i < len {
        if to_lower_byte(g_blob[off + i]) != to_lower_byte(s[i]) {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn slice_eq_ci_lit(s: const u8[:], start: i64, len: i64, lit: const u8[:]) -> bool {
    if len != lit.len || start + len > s.len {
        return false;
    }
    var i: i64 = 0;
    while i < len {
        if to_lower_byte(s[start + i]) != to_lower_byte(lit[i]) {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn slice_eq_lit(s: const u8[:], lit: const u8[:]) -> bool {
    if s.len != lit.len {
        return false;
    }
    var i: i64 = 0;
    while i < s.len {
        if s[i] != lit[i] {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn slice_eq_ci(s: const u8[:], lit: const u8[:]) -> bool {
    if s.len != lit.len {
        return false;
    }
    var i: i64 = 0;
    while i < s.len {
        if to_lower_byte(s[i]) != to_lower_byte(lit[i]) {
            return false;
        }
        i = i + 1;
    }
    return true;
}

fn slice_has_byte(s: const u8[:], b: u8) -> bool {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == b {
            return true;
        }
        i = i + 1;
    }
    return false;
}

fn blob_has_byte(off: i64, len: i64, b: u8) -> bool {
    var i: i64 = 0;
    while i < len {
        if g_blob[off + i] == b {
            return true;
        }
        i = i + 1;
    }
    return false;
}

fn out_push_lit(out: u8[>..]&, s: const u8[:]) {
    var i: i64 = 0;
    while i < s.len {
        out.push(s[i]);
        i = i + 1;
    }
}

fn out_push_blob(out: u8[>..]&, off: i64, len: i64) {
    var i: i64 = 0;
    while i < len {
        out.push(g_blob[off + i]);
        i = i + 1;
    }
}

fn out_push_lower_blob(out: u8[>..]&, off: i64, len: i64) {
    var i: i64 = 0;
    while i < len {
        out.push(to_lower_byte(g_blob[off + i]));
        i = i + 1;
    }
}

fn out_push_slice(out: u8[>..]&, s: const u8[:], start: i64, end_idx: i64) {
    var i = start;
    while i < end_idx {
        out.push(s[i]);
        i = i + 1;
    }
}

fn out_push_u64(out: u8[>..]&, v: i64) {
    if v == 0 {
        out.push(48);
        return;
    }
    var n = v;
    if n < 0 {
        out.push(45);
        n = -n;
    }
    var tmp: u8[..24] = [];
    while n > 0 {
        tmp.push((48 + (n % 10) as u8));
        n = n / 10;
    }
    var i = tmp.len - 1;
    while i >= 0 {
        out.push(tmp[i]);
        i = i - 1;
    }
}

fn out_push_path(out: u8[>..]&) {
    var i: i64 = 0;
    while i < g_path.len {
        if i > 0 {
            out.push(44); // ','
        }
        out_push_u64(out, g_path[i]);
        i = i + 1;
    }
}

fn is_ascii_alpha(b: u8) -> bool {
    return (b >= 65 && b <= 90) || (b >= 97 && b <= 122);
}

fn is_tag_name_byte(b: u8) -> bool {
    return b > 32 && b != 62 && b != 47;
}

fn is_attr_name_byte(b: u8) -> bool {
    return b > 32 && b != 61 && b != 62 && b != 47;
}

fn is_void_tag_slice(s: const u8[:], start: i64, len: i64) -> bool {
    if len < 2 || len > 6 {
        return false;
    }
    let first = to_lower_byte(s[start]);
    if first == 97 { return slice_eq_ci_lit(s, start, len, "area"); }
    if first == 98 {
        return slice_eq_ci_lit(s, start, len, "br") || slice_eq_ci_lit(s, start, len, "base");
    }
    if first == 99 { return slice_eq_ci_lit(s, start, len, "col"); }
    if first == 101 { return slice_eq_ci_lit(s, start, len, "embed"); }
    if first == 104 { return slice_eq_ci_lit(s, start, len, "hr"); }
    if first == 105 {
        return slice_eq_ci_lit(s, start, len, "img") || slice_eq_ci_lit(s, start, len, "input");
    }
    if first == 108 { return slice_eq_ci_lit(s, start, len, "link"); }
    if first == 109 { return slice_eq_ci_lit(s, start, len, "meta"); }
    if first == 112 { return slice_eq_ci_lit(s, start, len, "param"); }
    if first == 115 { return slice_eq_ci_lit(s, start, len, "source"); }
    if first == 116 { return slice_eq_ci_lit(s, start, len, "track"); }
    if first == 119 { return slice_eq_ci_lit(s, start, len, "wbr"); }
    return false;
}

fn is_void_tag_blob(off: i64, len: i64) -> bool {
    if len < 2 || len > 6 {
        return false;
    }
    let first = to_lower_byte(g_blob[off]);
    if first == 97 { return blob_eq_lit_ci(off, len, "area"); }
    if first == 98 {
        return blob_eq_lit_ci(off, len, "br") || blob_eq_lit_ci(off, len, "base");
    }
    if first == 99 { return blob_eq_lit_ci(off, len, "col"); }
    if first == 101 { return blob_eq_lit_ci(off, len, "embed"); }
    if first == 104 { return blob_eq_lit_ci(off, len, "hr"); }
    if first == 105 {
        return blob_eq_lit_ci(off, len, "img") || blob_eq_lit_ci(off, len, "input");
    }
    if first == 108 { return blob_eq_lit_ci(off, len, "link"); }
    if first == 109 { return blob_eq_lit_ci(off, len, "meta"); }
    if first == 112 { return blob_eq_lit_ci(off, len, "param"); }
    if first == 115 { return blob_eq_lit_ci(off, len, "source"); }
    if first == 116 { return blob_eq_lit_ci(off, len, "track"); }
    if first == 119 { return blob_eq_lit_ci(off, len, "wbr"); }
    return false;
}

fn is_raw_text_tag_slice(s: const u8[:], start: i64, len: i64) -> bool {
    return slice_eq_ci_lit(s, start, len, "script") || slice_eq_ci_lit(s, start, len, "style");
}

fn is_raw_text_tag_blob(off: i64, len: i64) -> bool {
    return blob_eq_lit_ci(off, len, "script") || blob_eq_lit_ci(off, len, "style");
}

fn push_utf8(out: u8[>..]&, code: i64) {
    if code <= 127 {
        out.push((code as u8));
    } else if code <= 2047 {
        out.push((192 | (code >> 6) as u8));
        out.push((128 | (code & 63) as u8));
    } else if code <= 65535 {
        out.push((224 | (code >> 12) as u8));
        out.push((128 | ((code >> 6) & 63)) as u8);
        out.push((128 | (code & 63)) as u8);
    } else if code <= 1114111 {
        out.push((240 | (code >> 18)) as u8);
        out.push((128 | ((code >> 12) & 63)) as u8);
        out.push((128 | ((code >> 6) & 63)) as u8);
        out.push((128 | (code & 63)) as u8);
    }
}

fn parse_numeric_entity(s: const u8[:], start: i64, end_idx: i64) -> i64 {
    let len = end_idx - start;
    if len < 2 {
        return -1;
    }
    let second = s[start + 1];
    if second == 120 || second == 88 {
        if len < 3 {
            return -1;
        }
        var val: i64 = 0;
        var i = start + 2;
        while i < end_idx {
            let b = s[i];
            var digit: i64 = -1;
            if b >= 48 && b <= 57 {
                digit = (b as i64) - 48;
            } else if b >= 97 && b <= 102 {
                digit = 10 + (b as i64) - 97;
            } else if b >= 65 && b <= 70 {
                digit = 10 + (b as i64) - 65;
            } else {
                return -1;
            }
            val = val * 16 + digit;
            if val > 1114111 {
                return -1;
            }
            i = i + 1;
        }
        return val;
    }
    var val: i64 = 0;
    var i = start + 1;
    while i < end_idx {
        let b = s[i];
        if b < 48 || b > 57 {
            return -1;
        }
        val = val * 10 + ((b as i64) - 48);
        if val > 1114111 {
            return -1;
        }
        i = i + 1;
    }
    return val;
}

fn decode_entities_into(out: u8[>..]&, s: const u8[:], start: i64, end_idx: i64) {
    var i = start;
    while i < end_idx {
        let run_start = i;
        while i < end_idx && s[i] != 38 {
            i = i + 1;
        }
        if i > run_start {
            out_push_slice(out, s, run_start, i);
        }
        if i >= end_idx {
            break;
        }
        // Try entity at i ('&')
        var j = i + 1;
        var limit = j + 16;
        if limit > end_idx {
            limit = end_idx;
        }
        var semi: i64 = -1;
        while j < limit {
            let b = s[j];
            if b <= 32 || b == 38 || b == 60 {
                break;
            }
            if b == 59 {
                semi = j;
                break;
            }
            j = j + 1;
        }
        var decoded = false;
        if semi > i + 1 {
            let es = i + 1;
            let elen = semi - es;
            if s[es] == 35 {
                let code = parse_numeric_entity(s, es, semi);
                if code > 0 && code <= 1114111 && !(code >= 55296 && code <= 57343) {
                    push_utf8(out, code);
                    decoded = true;
                }
            } else if slice_eq_ci_lit(s, es, elen, "amp") {
                out.push(38);
                decoded = true;
            } else if slice_eq_ci_lit(s, es, elen, "lt") {
                out.push(60);
                decoded = true;
            } else if slice_eq_ci_lit(s, es, elen, "gt") {
                out.push(62);
                decoded = true;
            } else if slice_eq_ci_lit(s, es, elen, "quot") {
                out.push(34);
                decoded = true;
            } else if slice_eq_ci_lit(s, es, elen, "apos") {
                out.push(39);
                decoded = true;
            } else if slice_eq_ci_lit(s, es, elen, "nbsp") {
                out.push(194);
                out.push(160);
                decoded = true;
            }
        }
        if decoded {
            i = semi + 1;
        } else {
            out.push(38);
            i = i + 1;
        }
    }
}

fn escape_text_blob_into(out: u8[>..]&, off: i64, len: i64) {
    var i: i64 = 0;
    while i < len {
        let b = g_blob[off + i];
        if b == 38 {
            out_push_lit(out, "&amp;");
        } else if b == 60 {
            out_push_lit(out, "&lt;");
        } else if b == 62 {
            out_push_lit(out, "&gt;");
        } else {
            out.push(b);
        }
        i = i + 1;
    }
}

fn escape_attr_blob_into(out: u8[>..]&, off: i64, len: i64) {
    var i: i64 = 0;
    while i < len {
        let b = g_blob[off + i];
        if b == 38 {
            out_push_lit(out, "&amp;");
        } else if b == 60 {
            out_push_lit(out, "&lt;");
        } else if b == 62 {
            out_push_lit(out, "&gt;");
        } else if b == 34 {
            out_push_lit(out, "&quot;");
        } else {
            out.push(b);
        }
        i = i + 1;
    }
}

fn escape_text_into(out: u8[>..]&, s: const u8[:]) {
    var i: i64 = 0;
    while i < s.len {
        let b = s[i];
        if b == 38 {
            out_push_lit(out, "&amp;");
        } else if b == 60 {
            out_push_lit(out, "&lt;");
        } else if b == 62 {
            out_push_lit(out, "&gt;");
        } else {
            out.push(b);
        }
        i = i + 1;
    }
}

fn escape_attr_into(out: u8[>..]&, s: const u8[:]) {
    var i: i64 = 0;
    while i < s.len {
        let b = s[i];
        if b == 38 {
            out_push_lit(out, "&amp;");
        } else if b == 60 {
            out_push_lit(out, "&lt;");
        } else if b == 62 {
            out_push_lit(out, "&gt;");
        } else if b == 34 {
            out_push_lit(out, "&quot;");
        } else {
            out.push(b);
        }
        i = i + 1;
    }
}

fn new_node(kind: u8, ns: u8, name_off: i64, name_len: i64, text_off: i64, text_len: i64) -> i64 {
    let idx = g_nodes.len;
    let n = HtmlNode {
        kind: kind,
        ns: ns,
        name_off: name_off,
        name_len: name_len,
        text_off: text_off,
        text_len: text_len,
        parent: -1,
        first_child: -1,
        last_child: -1,
        next_sibling: -1,
        first_attr: -1,
        last_attr: -1,
    };
    g_nodes.push(n);
    return idx;
}

fn append_child(parent_idx: i64, child_idx: i64) {
    g_nodes[child_idx].parent = parent_idx;
    g_nodes[child_idx].next_sibling = -1;
    let last = g_nodes[parent_idx].last_child;
    if last < 0 {
        g_nodes[parent_idx].first_child = child_idx;
        g_nodes[parent_idx].last_child = child_idx;
    } else {
        g_nodes[last].next_sibling = child_idx;
        g_nodes[parent_idx].last_child = child_idx;
    }
}

fn find_attr_slice(node_idx: i64, name: const u8[:]) -> i64 {
    var a = g_nodes[node_idx].first_attr;
    while a >= 0 {
        if !g_attrs[a].removed && blob_eq_slice(g_attrs[a].name_off, g_attrs[a].name_len, name) {
            return a;
        }
        a = g_attrs[a].next;
    }
    return -1;
}

fn find_attr_blob(node_idx: i64, name_off: i64, name_len: i64) -> i64 {
    var a = g_nodes[node_idx].first_attr;
    while a >= 0 {
        if !g_attrs[a].removed {
            let alen = g_attrs[a].name_len;
            if alen == name_len {
                let aoff = g_attrs[a].name_off;
                var match_ok = true;
                var k: i64 = 0;
                while k < alen {
                    if g_blob[aoff + k] != g_blob[name_off + k] {
                        match_ok = false;
                        break;
                    }
                    k = k + 1;
                }
                if match_ok {
                    return a;
                }
            }
        }
        a = g_attrs[a].next;
    }
    return -1;
}

fn append_attr_raw(node_idx: i64, name_off: i64, name_len: i64, val_off: i64, val_len: i64, is_boolean: bool) {
    if find_attr_blob(node_idx, name_off, name_len) >= 0 {
        return;
    }
    let idx = g_attrs.len;
    let attr = HtmlAttr {
        name_off: name_off,
        name_len: name_len,
        val_off: val_off,
        val_len: val_len,
        is_boolean: is_boolean,
        removed: false,
        next: -1,
    };
    g_attrs.push(attr);
    let last = g_nodes[node_idx].last_attr;
    if last < 0 {
        g_nodes[node_idx].first_attr = idx;
        g_nodes[node_idx].last_attr = idx;
    } else {
        g_attrs[last].next = idx;
        g_nodes[node_idx].last_attr = idx;
    }
}

fn set_attr_slice(node_idx: i64, name: const u8[:], val: const u8[:]) {
    var a = g_nodes[node_idx].first_attr;
    while a >= 0 {
        if blob_eq_slice(g_attrs[a].name_off, g_attrs[a].name_len, name) {
            let voff = blob_push_bytes(val);
            g_attrs[a].val_off = voff;
            g_attrs[a].val_len = val.len;
            g_attrs[a].is_boolean = false;
            g_attrs[a].removed = false;
            return;
        }
        a = g_attrs[a].next;
    }
    let noff = blob_push_bytes(name);
    let voff = blob_push_bytes(val);
    let idx = g_attrs.len;
    let attr = HtmlAttr {
        name_off: noff,
        name_len: name.len,
        val_off: voff,
        val_len: val.len,
        is_boolean: false,
        removed: false,
        next: -1,
    };
    g_attrs.push(attr);
    let last = g_nodes[node_idx].last_attr;
    if last < 0 {
        g_nodes[node_idx].first_attr = idx;
        g_nodes[node_idx].last_attr = idx;
    } else {
        g_attrs[last].next = idx;
        g_nodes[node_idx].last_attr = idx;
    }
}

fn set_attr_blob_val_from_slice(node_idx: i64, name_off: i64, name_len: i64, val: const u8[:]) {
    let existing = find_attr_blob(node_idx, name_off, name_len);
    let voff = blob_push_bytes(val);
    if existing >= 0 {
        g_attrs[existing].val_off = voff;
        g_attrs[existing].val_len = val.len;
        g_attrs[existing].is_boolean = false;
        g_attrs[existing].removed = false;
        return;
    }
    let idx = g_attrs.len;
    let attr = HtmlAttr {
        name_off: name_off,
        name_len: name_len,
        val_off: voff,
        val_len: val.len,
        is_boolean: false,
        removed: false,
        next: -1,
    };
    g_attrs.push(attr);
    let last = g_nodes[node_idx].last_attr;
    if last < 0 {
        g_nodes[node_idx].first_attr = idx;
        g_nodes[node_idx].last_attr = idx;
    } else {
        g_attrs[last].next = idx;
        g_nodes[node_idx].last_attr = idx;
    }
}

fn remove_attr_slice(node_idx: i64, name: const u8[:]) {
    var a = g_nodes[node_idx].first_attr;
    while a >= 0 {
        if !g_attrs[a].removed && blob_eq_slice(g_attrs[a].name_off, g_attrs[a].name_len, name) {
            g_attrs[a].removed = true;
            return;
        }
        a = g_attrs[a].next;
    }
}

fn skip_ws(s: const u8[:], start: i64) -> i64 {
    var i = start;
    while i < s.len && s[i] <= 32 {
        i = i + 1;
    }
    return i;
}

fn find_byte(s: const u8[:], target: u8, start: i64) -> i64 {
    var i = start;
    while i < s.len {
        if s[i] == target {
            return i;
        }
        i = i + 1;
    }
    return -1;
}

fn find_comment_end(s: const u8[:], start: i64) -> i64 {
    var i = start;
    while i + 2 < s.len {
        if s[i] == 45 && s[i + 1] == 45 && s[i + 2] == 62 {
            return i;
        }
        i = i + 1;
    }
    return -1;
}

fn flush_text() {
    if g_text_buf.len == 0 {
        return;
    }
    let parent = g_stack[g_stack.len - 1];
    let has_amp = slice_has_byte(g_text_buf, 38);
    let last = g_nodes[parent].last_child;
    if last >= 0 && g_nodes[last].kind == NODE_TEXT {
        // Merge adjacent text nodes (matching HtmlDom#flush_text)
        g_tmp_buf.clear();
        let prev_off = g_nodes[last].text_off;
        let prev_len = g_nodes[last].text_len;
        out_push_blob(g_tmp_buf, prev_off, prev_len);
        if has_amp {
            decode_entities_into(g_tmp_buf, g_text_buf, 0, g_text_buf.len);
        } else {
            out_push_slice(g_tmp_buf, g_text_buf, 0, g_text_buf.len);
        }
        let new_off = blob_push_bytes(g_tmp_buf);
        g_nodes[last].text_off = new_off;
        g_nodes[last].text_len = g_tmp_buf.len;
    } else {
        let off = g_blob.len;
        if has_amp {
            decode_entities_into(g_blob, g_text_buf, 0, g_text_buf.len);
        } else {
            out_push_slice(g_blob, g_text_buf, 0, g_text_buf.len);
        }
        let tlen = g_blob.len - off;
        let node = new_node(NODE_TEXT, g_nodes[parent].ns, 0, 0, off, tlen);
        append_child(parent, node);
    }
    g_text_buf.clear();
}

fn pop_matching_tag(s: const u8[:], close_start: i64, close_len: i64) {
    var idx = g_stack.len - 1;
    while idx >= 1 {
        let nidx = g_stack[idx];
        if blob_eq_slice_ci(g_nodes[nidx].name_off, g_nodes[nidx].name_len, s[close_start..close_start + close_len]) {
            g_stack.resize(idx);
            return;
        }
        idx = idx - 1;
    }
}

fn dom_parse(source: const u8[:]) -> i64 {
    dom_reset();
    let root = new_node(NODE_DOCUMENT, NS_HTML, 0, 0, 0, 0);
    g_stack.push(root);
    let len = source.len;
    var i: i64 = 0;

    while i < len {
        if source[i] != 60 {
            let tstart = i;
            i = i + 1;
            while i < len && source[i] != 60 {
                i = i + 1;
            }
            out_push_slice(g_text_buf, source, tstart, i);
            continue;
        }
        if i + 1 >= len {
            g_text_buf.push(60);
            i = i + 1;
            continue;
        }
        let nb = source[i + 1];
        if nb == 33 {
            if i + 3 < len && source[i + 2] == 45 && source[i + 3] == 45 {
                flush_text();
                let close_idx = find_comment_end(source, i + 4);
                var cend = len;
                var next_i = len;
                if close_idx >= 0 {
                    cend = close_idx;
                    next_i = close_idx + 3;
                }
                let coff = blob_push_range(source, i + 4, cend);
                let parent = g_stack[g_stack.len - 1];
                let cnode = new_node(NODE_COMMENT, g_nodes[parent].ns, 0, 0, coff, cend - (i + 4));
                append_child(parent, cnode);
                i = next_i;
                continue;
            }
            flush_text();
            let gt = find_byte(source, 62, i + 2);
            i = len;
            if gt >= 0 {
                i = gt + 1;
            }
            continue;
        }
        if nb == 47 {
            if i + 2 < len && is_ascii_alpha(source[i + 2]) {
                flush_text();
                var j = i + 2;
                while j < len && is_tag_name_byte(source[j]) {
                    j = j + 1;
                }
                pop_matching_tag(source, i + 2, j - (i + 2));
                let gt = find_byte(source, 62, j);
                i = len;
                if gt >= 0 {
                    i = gt + 1;
                }
                continue;
            }
            g_text_buf.push(60);
            i = i + 1;
            continue;
        }
        if !is_ascii_alpha(nb) {
            g_text_buf.push(60);
            i = i + 1;
            continue;
        }

        flush_text();
        let parent = g_stack[g_stack.len - 1];
        var j = i + 1;
        while j < len && is_tag_name_byte(source[j]) {
            j = j + 1;
        }
        let raw_start = i + 1;
        let raw_len = j - raw_start;
        let is_svg_tag = slice_eq_ci_lit(source, raw_start, raw_len, "svg");
        let is_fo_tag = slice_eq_ci_lit(source, raw_start, raw_len, "foreignobject");
        var tag_ns: u8 = NS_HTML;
        var child_ns: u8 = NS_HTML;
        var name_off: i64 = 0;
        if is_svg_tag {
            tag_ns = NS_SVG;
            child_ns = NS_SVG;
            name_off = blob_push_bytes("svg");
        } else if g_nodes[parent].ns == NS_SVG {
            tag_ns = NS_SVG;
            name_off = blob_push_range(source, raw_start, j);
            if is_fo_tag {
                child_ns = NS_HTML;
            } else {
                child_ns = NS_SVG;
            }
        } else {
            tag_ns = NS_HTML;
            child_ns = NS_HTML;
            name_off = blob_push_lower_range(source, raw_start, j);
        }

        let elem = new_node(NODE_ELEMENT, child_ns, name_off, raw_len, 0, 0);
        var self_closing = false;

        // Parse attributes
        while j < len {
            j = skip_ws(source, j);
            if j >= len {
                break;
            }
            let b = source[j];
            if b == 62 {
                j = j + 1;
                break;
            }
            if b == 47 {
                if j + 1 < len && source[j + 1] == 62 {
                    self_closing = true;
                    j = j + 2;
                    break;
                }
                j = j + 1;
                continue;
            }
            let astart = j;
            while j < len && is_attr_name_byte(source[j]) {
                j = j + 1;
            }
            if j == astart {
                j = j + 1;
                continue;
            }
            var aname_off: i64 = 0;
            if tag_ns == NS_SVG {
                aname_off = blob_push_range(source, astart, j);
            } else {
                aname_off = blob_push_lower_range(source, astart, j);
            }
            let aname_len = j - astart;
            j = skip_ws(source, j);
            if j < len && source[j] == 61 {
                j = j + 1;
                j = skip_ws(source, j);
                var vs = j;
                var ve = j;
                if j < len {
                    let q = source[j];
                    if q == 34 || q == 39 {
                        j = j + 1;
                        vs = j;
                        while j < len && source[j] != q {
                            j = j + 1;
                        }
                        ve = j;
                        if j < len && source[j] == q {
                            j = j + 1;
                        }
                    } else {
                        vs = j;
                        while j < len && source[j] > 32 && source[j] != 62 {
                            j = j + 1;
                        }
                        ve = j;
                    }
                }
                let voff = g_blob.len;
                var has_amp = false;
                var k = vs;
                while k < ve {
                    if source[k] == 38 {
                        has_amp = true;
                        break;
                    }
                    k = k + 1;
                }
                if has_amp {
                    decode_entities_into(g_blob, source, vs, ve);
                } else {
                    out_push_slice(g_blob, source, vs, ve);
                }
                let vlen = g_blob.len - voff;
                append_attr_raw(elem, aname_off, aname_len, voff, vlen, false);
            } else {
                append_attr_raw(elem, aname_off, aname_len, 0, 0, true);
            }
        }

        i = j;
        append_child(parent, elem);

        let is_void = tag_ns == NS_HTML && is_void_tag_slice(source, raw_start, raw_len);
        let is_svg_sc = tag_ns == NS_SVG && self_closing;
        if is_void || is_svg_sc {
            continue;
        }
        if tag_ns == NS_HTML && is_raw_text_tag_slice(source, raw_start, raw_len) {
            let rstart = i;
            var close_start = len;
            var close_end = len;
            var ri = i;
            while ri < len {
                if source[ri] == 60 && ri + 1 < len && source[ri + 1] == 47 {
                    if slice_eq_ci_lit(source, ri + 2, raw_len, source[raw_start..raw_start + raw_len]) {
                        let after_pos = ri + 2 + raw_len;
                        var ok_after = after_pos >= len;
                        if !ok_after {
                            let ab = source[after_pos];
                            ok_after = ab <= 32 || ab == 62 || ab == 47;
                        }
                        if ok_after {
                            close_start = ri;
                            let gt2 = find_byte(source, 62, after_pos);
                            if gt2 >= 0 {
                                close_end = gt2 + 1;
                            } else {
                                close_end = len;
                            }
                            break;
                        }
                    }
                }
                ri = ri + 1;
            }
            if close_start > rstart {
                let boff = blob_push_range(source, rstart, close_start);
                let tnode = new_node(NODE_TEXT, NS_HTML, 0, 0, boff, close_start - rstart);
                append_child(elem, tnode);
            }
            i = close_end;
        } else {
            g_stack.push(elem);
        }
    }
    flush_text();
    return root;
}

recursive fn serialize_node(out: u8[>..]&, idx: i64) {
    let n = g_nodes[idx];
    if n.kind == NODE_DOCUMENT {
        serialize_inner(out, idx);
        return;
    }
    if n.kind == NODE_COMMENT {
        out_push_lit(out, "<!--");
        out_push_blob(out, n.text_off, n.text_len);
        out_push_lit(out, "-->");
        return;
    }
    if n.kind == NODE_TEXT {
        let p = n.parent;
        if p >= 0 && g_nodes[p].ns == NS_HTML && is_raw_text_tag_blob(g_nodes[p].name_off, g_nodes[p].name_len) {
            out_push_blob(out, n.text_off, n.text_len);
        } else {
            escape_text_blob_into(out, n.text_off, n.text_len);
        }
        return;
    }
    out.push(60); // '<'
    out_push_blob(out, n.name_off, n.name_len);
    var a = n.first_attr;
    while a >= 0 {
        let attr = g_attrs[a];
        if !attr.removed {
            out.push(32);
            out_push_blob(out, attr.name_off, attr.name_len);
            if !(attr.is_boolean && attr.val_len == 0) {
                out.push(61);
                out.push(34);
                escape_attr_blob_into(out, attr.val_off, attr.val_len);
                out.push(34);
            }
        }
        a = attr.next;
    }
    out.push(62); // '>'
    if n.ns == NS_HTML && is_void_tag_blob(n.name_off, n.name_len) {
        return;
    }
    serialize_inner(out, idx);
    out.push(60);
    out.push(47);
    out_push_blob(out, n.name_off, n.name_len);
    out.push(62);
}

recursive fn serialize_inner(out: u8[>..]&, idx: i64) {
    var c = g_nodes[idx].first_child;
    while c >= 0 {
        serialize_node(out, c);
        c = g_nodes[c].next_sibling;
    }
}

recursive fn find_first_by_tag(node_idx: i64, target: const u8[:]) -> i64 {
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        if g_nodes[c].kind == NODE_ELEMENT && blob_eq_slice_ci(g_nodes[c].name_off, g_nodes[c].name_len, target) {
            return c;
        }
        let found = find_first_by_tag(c, target);
        if found >= 0 {
            return found;
        }
        c = g_nodes[c].next_sibling;
    }
    return -1;
}

fn wrap_in_context(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) {
    g_wrap_buf.clear();
    if slice_eq_lit(ctx_ns, "svg") {
        if slice_eq_ci(ctx_tag, "svg") {
            out_push_lit(g_wrap_buf, "<svg>");
            out_push_slice(g_wrap_buf, html, 0, html.len);
            out_push_lit(g_wrap_buf, "</svg>");
        } else {
            out_push_lit(g_wrap_buf, "<svg><");
            out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
            out_push_lit(g_wrap_buf, ">");
            out_push_slice(g_wrap_buf, html, 0, html.len);
            out_push_lit(g_wrap_buf, "</");
            out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
            out_push_lit(g_wrap_buf, "></svg>");
        }
        return;
    }
    if slice_eq_ci(ctx_tag, "table") {
        out_push_lit(g_wrap_buf, "<table>");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</table>");
    } else if slice_eq_ci(ctx_tag, "tbody") || slice_eq_ci(ctx_tag, "thead") || slice_eq_ci(ctx_tag, "tfoot") {
        out_push_lit(g_wrap_buf, "<table><");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, ">");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, "></table>");
    } else if slice_eq_ci(ctx_tag, "tr") {
        out_push_lit(g_wrap_buf, "<table><tbody><tr>");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</tr></tbody></table>");
    } else if slice_eq_ci(ctx_tag, "td") || slice_eq_ci(ctx_tag, "th") {
        out_push_lit(g_wrap_buf, "<table><tbody><tr><");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, ">");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, "></tr></tbody></table>");
    } else if slice_eq_ci(ctx_tag, "select") {
        out_push_lit(g_wrap_buf, "<select>");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</select>");
    } else if slice_eq_ci(ctx_tag, "option") {
        out_push_lit(g_wrap_buf, "<select><option>");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</option></select>");
    } else {
        out_push_lit(g_wrap_buf, "<");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, ">");
        out_push_slice(g_wrap_buf, html, 0, html.len);
        out_push_lit(g_wrap_buf, "</");
        out_push_slice(g_wrap_buf, ctx_tag, 0, ctx_tag.len);
        out_push_lit(g_wrap_buf, ">");
    }
}

fn parse_fragment_root(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> i64 {
    wrap_in_context(html, ctx_tag, ctx_ns);
    let doc = dom_parse(g_wrap_buf);
    var body = find_first_by_tag(doc, "body");
    if body < 0 {
        body = doc;
    }
    if slice_eq_lit(ctx_tag, "body") {
        return body;
    }
    return find_first_by_tag(body, ctx_tag);
}

// ---- High-level single-parse operations ----

// Output format (length-prefixed binary-safe frames, never breaks on newlines/tabs/braces):
//   [u32_be final_html_len][final_html]
//   [u32_be binding_count]
//   for each binding:
//     [u8 kind: 'T'=text, 'A'=attr]
//     [u32_be path_len][path_csv]
//     [u32_be attr_name_len][attr_name]
//     [u32_be expr_len][expr]
fn out_push_u32_be(out: u8[>..]&, v: i64) {
    out.push(((v >> 24) & 255) as u8);
    out.push(((v >> 16) & 255) as u8);
    out.push(((v >> 8) & 255) as u8);
    out.push((v & 255) as u8);
}

fn meta_push_binding(kind: u8, attr_off: i64, attr_len: i64, expr_off: i64, expr_len: i64) {
    g_meta.push(kind);
    g_meta.push(9); // '\t'
    out_push_path(g_meta);
    g_meta.push(9);
    out_push_u64(g_meta, attr_len);
    g_meta.push(9);
    out_push_u64(g_meta, expr_len);
    g_meta.push(10); // '\n'
    if attr_len > 0 {
        out_push_blob(g_meta, attr_off, attr_len);
    }
    if expr_len > 0 {
        out_push_blob(g_meta, expr_off, expr_len);
    }
    g_meta.push(10);
}

recursive fn walk_extract_bindings(node_idx: i64, count: i64&) {
    let kind = g_nodes[node_idx].kind;
    if kind == NODE_TEXT {
        let off = g_nodes[node_idx].text_off;
        let len = g_nodes[node_idx].text_len;
        if blob_has_byte(off, len, 123) && blob_has_byte(off, len, 125) {
            meta_push_binding(84, 0, 0, off, len); // 'T'
            count = count + 1;
            let sp = blob_push_bytes(" ");
            g_nodes[node_idx].text_off = sp;
            g_nodes[node_idx].text_len = 1;
        }
    } else if kind == NODE_ELEMENT {
        var a = g_nodes[node_idx].first_attr;
        while a >= 0 {
            if !g_attrs[a].removed {
                let voff = g_attrs[a].val_off;
                let vlen = g_attrs[a].val_len;
                if blob_has_byte(voff, vlen, 123) && blob_has_byte(voff, vlen, 125) {
                    meta_push_binding(65, g_attrs[a].name_off, g_attrs[a].name_len, voff, vlen); // 'A'
                    count = count + 1;
                    g_attrs[a].removed = true;
                }
            }
            a = g_attrs[a].next;
        }
    }
    var idx: i64 = 0;
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        g_path.push(idx);
        walk_extract_bindings(c, count);
        g_path.pop();
        idx = idx + 1;
        c = g_nodes[c].next_sibling;
    }
}

fn op_extract_bindings(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    let root = parse_fragment_root(html, ctx_tag, ctx_ns);
    if root < 0 {
        g_out.clear();
        out_push_u64(g_out, html.len);
        g_out.push(10);
        out_push_slice(g_out, html, 0, html.len);
        g_out.push(10);
        g_out.push(48); // '0'
        g_out.push(10);
        return g_out;
    }
    g_meta.clear();
    g_path.clear();
    var count: i64 = 0;
    var idx: i64 = 0;
    var c = g_nodes[root].first_child;
    while c >= 0 {
        g_path.push(idx);
        walk_extract_bindings(c, count);
        g_path.pop();
        idx = idx + 1;
        c = g_nodes[c].next_sibling;
    }
    g_tmp_buf.clear();
    serialize_inner(g_tmp_buf, root);
    g_out.clear();
    out_push_u64(g_out, g_tmp_buf.len);
    g_out.push(10);
    out_push_slice(g_out, g_tmp_buf, 0, g_tmp_buf.len);
    g_out.push(10);
    out_push_u64(g_out, count);
    g_out.push(10);
    out_push_slice(g_out, g_meta, 0, g_meta.len);
    return g_out;
}

fn parse_anchor_id(off: i64, len: i64, prefix: const u8[:]) -> i64 {
    var start: i64 = 0;
    let mpref = "mochi-template-";
    if len > mpref.len {
        var is_mp = true;
        var k: i64 = 0;
        while k < mpref.len {
            if g_blob[off + k] != mpref[k] {
                is_mp = false;
                break;
            }
            k = k + 1;
        }
        if is_mp {
            start = mpref.len;
        }
    }
    if len - start <= prefix.len {
        return -1;
    }
    var k: i64 = 0;
    while k < prefix.len {
        if g_blob[off + start + k] != prefix[k] {
            return -1;
        }
        k = k + 1;
    }
    var id: i64 = 0;
    var i = start + prefix.len;
    while i < len {
        let b = g_blob[off + i];
        if b < 48 || b > 57 {
            return -1;
        }
        id = id * 10 + ((b as i64) - 48);
        i = i + 1;
    }
    return id;
}

recursive fn walk_anchor_paths(node_idx: i64, prefix: const u8[:]) {
    let kind = g_nodes[node_idx].kind;
    if kind == NODE_COMMENT {
        let id = parse_anchor_id(g_nodes[node_idx].text_off, g_nodes[node_idx].text_len, prefix);
        if id >= 0 {
            out_push_u64(g_out, id);
            g_out.push(9);
            out_push_path(g_out);
            g_out.push(10);
        }
    } else if kind == NODE_ELEMENT {
        let id = parse_anchor_id(g_nodes[node_idx].name_off, g_nodes[node_idx].name_len, prefix);
        if id >= 0 {
            out_push_u64(g_out, id);
            g_out.push(9);
            out_push_path(g_out);
            g_out.push(10);
        }
    }
    var idx: i64 = 0;
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        g_path.push(idx);
        walk_anchor_paths(c, prefix);
        g_path.pop();
        idx = idx + 1;
        c = g_nodes[c].next_sibling;
    }
}

fn op_anchor_paths(html: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], kind: i64) -> const u8[:] {
    let root = parse_fragment_root(html, ctx_tag, ctx_ns);
    g_out.clear();
    if root < 0 {
        return g_out;
    }
    g_path.clear();
    var idx: i64 = 0;
    var c = g_nodes[root].first_child;
    while c >= 0 {
        g_path.push(idx);
        if kind == 0 {
            walk_anchor_paths(c, "if-anchor-");
        } else {
            walk_anchor_paths(c, "each-anchor-");
        }
        g_path.pop();
        idx = idx + 1;
        c = g_nodes[c].next_sibling;
    }
    return g_out;
}

recursive fn find_marker_node(node_idx: i64, marker: const u8[:]) -> i64 {
    let kind = g_nodes[node_idx].kind;
    if kind == NODE_ELEMENT {
        let mpref = "mochi-template-";
        let nlen = g_nodes[node_idx].name_len;
        let noff = g_nodes[node_idx].name_off;
        if nlen == mpref.len + marker.len {
            var ok = true;
            var k: i64 = 0;
            while k < mpref.len {
                if g_blob[noff + k] != mpref[k] {
                    ok = false;
                    break;
                }
                k = k + 1;
            }
            if ok {
                k = 0;
                while k < marker.len {
                    if g_blob[noff + mpref.len + k] != marker[k] {
                        ok = false;
                        break;
                    }
                    k = k + 1;
                }
            }
            if ok {
                return node_idx;
            }
        }
    } else if kind == NODE_COMMENT {
        if blob_eq_slice(g_nodes[node_idx].text_off, g_nodes[node_idx].text_len, marker) {
            return node_idx;
        }
    }
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        let found = find_marker_node(c, marker);
        if found >= 0 {
            return found;
        }
        c = g_nodes[c].next_sibling;
    }
    return -1;
}

fn op_context_for_marker(template: const u8[:], marker: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    wrap_in_context(template, ctx_tag, ctx_ns);
    let doc = dom_parse(g_wrap_buf);
    var body = find_first_by_tag(doc, "body");
    if body < 0 {
        body = doc;
    }
    let anchor = find_marker_node(body, marker);
    if anchor < 0 || g_nodes[anchor].parent < 0 {
        g_out.clear();
        return g_out;
    }
    let parent = g_nodes[anchor].parent;
    g_ancestors.clear();
    var cur = parent;
    while cur >= 0 {
        g_ancestors.push(cur);
        cur = g_nodes[cur].parent;
    }
    var ns_is_svg = slice_eq_lit(ctx_ns, "svg");
    var i = g_ancestors.len - 1;
    while i >= 0 {
        let anc = g_ancestors[i];
        if blob_eq_lit_ci(g_nodes[anc].name_off, g_nodes[anc].name_len, "svg") {
            ns_is_svg = true;
        } else if blob_eq_lit_ci(g_nodes[anc].name_off, g_nodes[anc].name_len, "foreignobject") {
            ns_is_svg = false;
        }
        i = i - 1;
    }
    g_out.clear();
    out_push_blob(g_out, g_nodes[parent].name_off, g_nodes[parent].name_len);
    g_out.push(9);
    if ns_is_svg {
        out_push_lit(g_out, "svg");
    } else {
        out_push_lit(g_out, "html");
    }
    return g_out;
}

// spec lines: "<path_csv>\t<event>\t<method_sym>\t<modifiers_csv>\n"
fn op_place_events(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], spec: const u8[:]) -> const u8[:] {
    let root = parse_fragment_root(template, ctx_tag, ctx_ns);
    if root < 0 {
        g_out.clear();
        out_push_slice(g_out, template, 0, template.len);
        return g_out;
    }
    var pos: i64 = 0;
    while pos < spec.len {
        var line_end = pos;
        while line_end < spec.len && spec[line_end] != 10 {
            line_end = line_end + 1;
        }
        if line_end > pos {
            var t1 = pos;
            while t1 < line_end && spec[t1] != 9 { t1 = t1 + 1; }
            var t2 = t1 + 1;
            while t2 < line_end && spec[t2] != 9 { t2 = t2 + 1; }
            var t3 = t2 + 1;
            while t3 < line_end && spec[t3] != 9 { t3 = t3 + 1; }
            if t1 < line_end && t2 < line_end && t3 <= line_end {
                // Walk path from root
                var node = root;
                var ppos = pos;
                var ok = true;
                while ppos < t1 {
                    var cidx: i64 = 0;
                    while ppos < t1 && spec[ppos] != 44 {
                        cidx = cidx * 10 + ((spec[ppos] as i64) - 48);
                        ppos = ppos + 1;
                    }
                    if ppos < t1 && spec[ppos] == 44 {
                        ppos = ppos + 1;
                    }
                    var child = g_nodes[node].first_child;
                    var k: i64 = 0;
                    while child >= 0 && k < cidx {
                        child = g_nodes[child].next_sibling;
                        k = k + 1;
                    }
                    if child < 0 {
                        ok = false;
                        break;
                    }
                    node = child;
                }
                if ok {
                    g_tmp_buf.clear();
                    out_push_lit(g_tmp_buf, "data-mochi-");
                    out_push_slice(g_tmp_buf, spec, t1 + 1, t2);
                    set_attr_slice(node, g_tmp_buf, spec[t2 + 1..t3]);
                    if t3 < line_end && t3 + 1 < line_end {
                        g_tmp_buf.clear();
                        out_push_lit(g_tmp_buf, "data-mochi-modifiers-");
                        out_push_slice(g_tmp_buf, spec, t1 + 1, t2);
                        set_attr_slice(node, g_tmp_buf, spec[t3 + 1..line_end]);
                    }
                }
            }
        }
        pos = line_end + 1;
    }
    g_out.clear();
    serialize_inner(g_out, root);
    return g_out;
}

// spec lines: "<path_csv>\t<attr_name>\n"
fn op_defer_svg(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:], spec: const u8[:]) -> const u8[:] {
    let root = parse_fragment_root(template, ctx_tag, ctx_ns);
    if root < 0 {
        g_out.clear();
        out_push_slice(g_out, template, 0, template.len);
        return g_out;
    }
    var changed = false;
    var root_is_svg = slice_eq_lit(ctx_ns, "svg");
    g_path.clear();
    walk_defer_svg(root, root_is_svg, spec, changed);
    if !changed {
        g_out.clear();
        out_push_slice(g_out, template, 0, template.len);
        return g_out;
    }
    g_out.clear();
    serialize_inner(g_out, root);
    return g_out;
}

fn spec_has_path_attr(spec: const u8[:], attr_off: i64, attr_len: i64) -> bool {
    g_tmp_buf.clear();
    out_push_path(g_tmp_buf);
    var pos: i64 = 0;
    while pos < spec.len {
        var line_end = pos;
        while line_end < spec.len && spec[line_end] != 10 {
            line_end = line_end + 1;
        }
        var t1 = pos;
        while t1 < line_end && spec[t1] != 9 { t1 = t1 + 1; }
        if t1 < line_end && (t1 - pos) == g_tmp_buf.len && (line_end - (t1 + 1)) == attr_len {
            var ok = true;
            var k: i64 = 0;
            while k < g_tmp_buf.len {
                if spec[pos + k] != g_tmp_buf[k] {
                    ok = false;
                    break;
                }
                k = k + 1;
            }
            if ok {
                k = 0;
                while k < attr_len {
                    if spec[t1 + 1 + k] != g_blob[attr_off + k] {
                        ok = false;
                        break;
                    }
                    k = k + 1;
                }
            }
            if ok {
                return true;
            }
        }
        pos = line_end + 1;
    }
    return false;
}

recursive fn walk_defer_svg(node_idx: i64, in_svg: bool, spec: const u8[:], changed: bool&) {
    var next_svg = in_svg;
    if g_nodes[node_idx].kind == NODE_ELEMENT {
        let is_svg = blob_eq_lit_ci(g_nodes[node_idx].name_off, g_nodes[node_idx].name_len, "svg");
        let is_fo = blob_eq_lit_ci(g_nodes[node_idx].name_off, g_nodes[node_idx].name_len, "foreignobject");
        if is_svg {
            next_svg = true;
        }
        if next_svg {
            var a = g_nodes[node_idx].first_attr;
            let orig_last = g_nodes[node_idx].last_attr;
            while a >= 0 {
                let next_a = g_attrs[a].next;
                if !g_attrs[a].removed && spec_has_path_attr(spec, g_attrs[a].name_off, g_attrs[a].name_len) {
                    let voff = g_attrs[a].val_off;
                    let vlen = g_attrs[a].val_len;
                    if vlen > 0 {
                        // Build new attr name: data-mochi-svg-<downcase name>
                        let dname_off = g_blob.len;
                        out_push_lit(g_blob, "data-mochi-svg-");
                        out_push_lower_blob(g_blob, g_attrs[a].name_off, g_attrs[a].name_len);
                        let dname_len = g_blob.len - dname_off;
                        g_attrs[a].removed = true;
                        let nidx = g_attrs.len;
                        let na = HtmlAttr {
                            name_off: dname_off,
                            name_len: dname_len,
                            val_off: voff,
                            val_len: vlen,
                            is_boolean: false,
                            removed: false,
                            next: -1,
                        };
                        g_attrs.push(na);
                        let last = g_nodes[node_idx].last_attr;
                        if last < 0 {
                            g_nodes[node_idx].first_attr = nidx;
                            g_nodes[node_idx].last_attr = nidx;
                        } else {
                            g_attrs[last].next = nidx;
                            g_nodes[node_idx].last_attr = nidx;
                        }
                        changed = true;
                    }
                }
                if a == orig_last {
                    break;
                }
                a = next_a;
            }
        }
        if is_fo {
            next_svg = false;
        }
    }
    var idx: i64 = 0;
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        g_path.push(idx);
        walk_defer_svg(c, next_svg, spec, changed);
        g_path.pop();
        idx = idx + 1;
        c = g_nodes[c].next_sibling;
    }
}

fn op_parse_and_serialize(html: const u8[:]) -> const u8[:] {
    let doc = dom_parse(html);
    g_out.clear();
    serialize_inner(g_out, doc);
    return g_out;
}

fn op_escape_text(s: const u8[:]) -> const u8[:] {
    g_out.clear();
    escape_text_into(g_out, s);
    return g_out;
}

fn op_escape_attribute(s: const u8[:]) -> const u8[:] {
    g_out.clear();
    escape_attr_into(g_out, s);
    return g_out;
}

fn op_decode_entities(s: const u8[:]) -> const u8[:] {
    g_out.clear();
    decode_entities_into(g_out, s, 0, s.len);
    return g_out;
}

// ---- Row compilation helpers (EachRowCompiler) ----

fn emit_slots_in_blob(off: i64, len: i64, kind: const u8[:], attr_off: i64, attr_len: i64) {
    // SENTINEL_START = \uE002 = EE 80 82, SENTINEL_END = \uE003 = EE 80 83
    var pos = off;
    let stop = off + len;
    while pos + 2 < stop {
        if g_blob[pos] == 238 && g_blob[pos + 1] == 128 && g_blob[pos + 2] == 130 {
            let num_start = pos + 3;
            var end_pos = num_start;
            var valid = false;
            var found_end = false;
            var slot_id: i64 = 0;
            while end_pos + 2 < stop {
                if g_blob[end_pos] == 238 && g_blob[end_pos + 1] == 128 && g_blob[end_pos + 2] == 131 {
                    found_end = true;
                    break;
                }
                end_pos = end_pos + 1;
            }
            if !found_end {
                return;
            }
            if end_pos > num_start {
                valid = true;
                var k = num_start;
                while k < end_pos {
                    let b = g_blob[k];
                    if b < 48 || b > 57 {
                        valid = false;
                        break;
                    }
                    slot_id = slot_id * 10 + ((b as i64) - 48);
                    k = k + 1;
                }
            }
            if valid {
                out_push_u64(g_out, slot_id);
                g_out.push(9);
                out_push_lit(g_out, kind);
                g_out.push(9);
                if attr_len > 0 {
                    out_push_blob(g_out, attr_off, attr_len);
                }
                g_out.push(10);
                pos = end_pos + 3;
            } else {
                pos = num_start;
            }
        } else {
            pos = pos + 1;
        }
    }
}

fn node_has_bind_attr(node_idx: i64, attr_off: i64, attr_len: i64) -> bool {
    g_tmp_buf.clear();
    out_push_lit(g_tmp_buf, "data-mochi-bind-");
    out_push_blob(g_tmp_buf, attr_off, attr_len);
    var a = g_nodes[node_idx].first_attr;
    while a >= 0 {
        if !g_attrs[a].removed && blob_eq_slice(g_attrs[a].name_off, g_attrs[a].name_len, g_tmp_buf) {
            return true;
        }
        a = g_attrs[a].next;
    }
    return false;
}

recursive fn walk_classify_slots(node_idx: i64) {
    let kind = g_nodes[node_idx].kind;
    if kind == NODE_TEXT {
        emit_slots_in_blob(g_nodes[node_idx].text_off, g_nodes[node_idx].text_len, "text", 0, 0);
        return;
    }
    if kind == NODE_ELEMENT {
        var a = g_nodes[node_idx].first_attr;
        while a >= 0 {
            if !g_attrs[a].removed {
                if node_has_bind_attr(node_idx, g_attrs[a].name_off, g_attrs[a].name_len) {
                    emit_slots_in_blob(g_attrs[a].val_off, g_attrs[a].val_len, "prop", g_attrs[a].name_off, g_attrs[a].name_len);
                } else {
                    emit_slots_in_blob(g_attrs[a].val_off, g_attrs[a].val_len, "attr", g_attrs[a].name_off, g_attrs[a].name_len);
                }
            }
            a = g_attrs[a].next;
        }
    }
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        walk_classify_slots(c);
        c = g_nodes[c].next_sibling;
    }
}

fn op_classify_slots(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    wrap_in_context(template, ctx_tag, ctx_ns);
    let doc = dom_parse(g_wrap_buf);
    var body = find_first_by_tag(doc, "body");
    if body < 0 {
        body = doc;
    }
    g_out.clear();
    walk_classify_slots(body);
    return g_out;
}

fn blob_has_sentinel_start(off: i64, len: i64) -> bool {
    var pos = off;
    let stop = off + len;
    while pos + 2 < stop {
        if g_blob[pos] == 238 && g_blob[pos + 1] == 128 && g_blob[pos + 2] == 130 {
            return true;
        }
        pos = pos + 1;
    }
    return false;
}

fn hex_digit_lower(v: i64) -> u8 {
    if v < 10 {
        return (48 + v) as u8;
    }
    return (87 + v) as u8;
}

fn out_push_json_escaped_blob(out: u8[>..]&, off: i64, len: i64) {
    out.push(34);
    var i = off;
    let stop = off + len;
    while i < stop {
        let b = g_blob[i];
        if b == 34 {
            out.push(92); out.push(34);
        } else if b == 92 {
            out.push(92); out.push(92);
        } else if b == 8 {
            out.push(92); out.push(98);
        } else if b == 12 {
            out.push(92); out.push(102);
        } else if b == 10 {
            out.push(92); out.push(110);
        } else if b == 13 {
            out.push(92); out.push(114);
        } else if b == 9 {
            out.push(92); out.push(116);
        } else if b < 32 {
            out.push(92); out.push(117); out.push(48); out.push(48);
            out.push(hex_digit_lower(((b as i64) >> 4) & 15));
            out.push(hex_digit_lower((b as i64) & 15));
        } else {
            out.push(b);
        }
        i = i + 1;
    }
    out.push(34);
}

recursive fn walk_defer_row_svg(node_idx: i64, in_svg: bool, changed: bool&) {
    var next_svg = in_svg;
    if g_nodes[node_idx].kind == NODE_ELEMENT {
        let is_svg = blob_eq_lit_ci(g_nodes[node_idx].name_off, g_nodes[node_idx].name_len, "svg");
        let is_fo = blob_eq_lit_ci(g_nodes[node_idx].name_off, g_nodes[node_idx].name_len, "foreignobject");
        if is_svg {
            next_svg = true;
        }
        if next_svg {
            var a = g_nodes[node_idx].first_attr;
            let orig_last = g_nodes[node_idx].last_attr;
            var aidx: i64 = 0;
            while a >= 0 {
                let next_a = g_attrs[a].next;
                if !g_attrs[a].removed {
                    let voff = g_attrs[a].val_off;
                    let vlen = g_attrs[a].val_len;
                    if blob_has_sentinel_start(voff, vlen) {
                        let noff = g_attrs[a].name_off;
                        let nlen = g_attrs[a].name_len;
                        g_tmp_buf.clear();
                        out_push_lit(g_tmp_buf, "{\"name\":");
                        out_push_json_escaped_blob(g_tmp_buf, noff, nlen);
                        out_push_lit(g_tmp_buf, ",\"template\":");
                        out_push_json_escaped_blob(g_tmp_buf, voff, vlen);
                        out_push_lit(g_tmp_buf, "}");
                        let jval_off = blob_push_bytes(g_tmp_buf);
                        let jval_len = g_tmp_buf.len;

                        let dname_off = g_blob.len;
                        out_push_lit(g_blob, "data-mochi-row-attr-");
                        out_push_u64(g_blob, aidx);
                        let dname_len = g_blob.len - dname_off;

                        g_attrs[a].removed = true;
                        let nidx = g_attrs.len;
                        let na = HtmlAttr {
                            name_off: dname_off,
                            name_len: dname_len,
                            val_off: jval_off,
                            val_len: jval_len,
                            is_boolean: false,
                            removed: false,
                            next: -1,
                        };
                        g_attrs.push(na);
                        let last = g_nodes[node_idx].last_attr;
                        if last < 0 {
                            g_nodes[node_idx].first_attr = nidx;
                            g_nodes[node_idx].last_attr = nidx;
                        } else {
                            g_attrs[last].next = nidx;
                            g_nodes[node_idx].last_attr = nidx;
                        }
                        changed = true;
                    }
                    aidx = aidx + 1;
                }
                if a == orig_last {
                    break;
                }
                a = next_a;
            }
        }
        if is_fo {
            next_svg = false;
        }
    }
    var c = g_nodes[node_idx].first_child;
    while c >= 0 {
        walk_defer_row_svg(c, next_svg, changed);
        c = g_nodes[c].next_sibling;
    }
}

fn op_defer_row_svg(template: const u8[:], ctx_tag: const u8[:], ctx_ns: const u8[:]) -> const u8[:] {
    let root = parse_fragment_root(template, ctx_tag, ctx_ns);
    if root < 0 {
        g_out.clear();
        out_push_slice(g_out, template, 0, template.len);
        return g_out;
    }
    var changed = false;
    var root_is_svg = slice_eq_lit(ctx_ns, "svg");
    walk_defer_row_svg(root, root_is_svg, changed);
    if !changed {
        g_out.clear();
        out_push_slice(g_out, template, 0, template.len);
        return g_out;
    }
    g_out.clear();
    serialize_inner(g_out, root);
    return g_out;
}
