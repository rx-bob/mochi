// Fast Goose implementations of Mochi's hottest template scanning & rewriting passes:
// - TemplateAttributes.placeholder_end / percent_literal_end / scan
// - TemplateExpressionParser.escape_literal_braces
// - TemplateExpressionParser.html_safe
namespace mochi_html;

var g_tpl_out: u8[>..] = [];

fn is_tpl_attr_name_byte(b: u8) -> bool {
    return (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 95 || b == 58 || b == 46 || b == 45;
}

fn is_percent_kind(b: u8) -> bool {
    return b == 81 || b == 113 || b == 87 || b == 119 || b == 73 || b == 105 || b == 82 || b == 114 || b == 83 || b == 115 || b == 88 || b == 120;
}

fn is_percent_interp(b: u8) -> bool {
    return b == 81 || b == 87 || b == 73 || b == 114 || b == 120 || b == 88;
}

fn percent_closing(d: u8) -> u8 {
    if d == 123 { return 125; }
    if d == 91 { return 93; }
    if d == 40 { return 41; }
    if d == 60 { return 62; }
    return d;
}

recursive fn tpl_percent_literal_end(text: const u8[:], index: i64) -> i64 {
    if index + 2 >= text.len {
        return -1;
    }
    let kind = text[index + 1];
    if !is_percent_kind(kind) {
        return -1;
    }
    let delim = text[index + 2];
    let closing = percent_closing(delim);
    let interp = is_percent_interp(kind);
    var depth: i64 = 1;
    var cursor = index + 3;
    while cursor < text.len {
        let b = text[cursor];
        if b == 92 {
            cursor = cursor + 2;
            continue;
        }
        if interp && b == 35 && cursor + 1 < text.len && text[cursor + 1] == 123 {
            let close_pos = tpl_matching_brace(text, cursor + 1);
            if close_pos < 0 {
                return text.len;
            }
            cursor = close_pos + 1;
            continue;
        }
        if b == closing {
            depth = depth - 1;
            if depth == 0 {
                return cursor + 1;
            }
        } else if delim != closing && b == delim {
            depth = depth + 1;
        }
        cursor = cursor + 1;
    }
    return text.len;
}

recursive fn tpl_skip_quoted(text: const u8[:], index: i64) -> i64 {
    let q = text[index];
    var cursor = index + 1;
    while cursor < text.len {
        let b = text[cursor];
        if b == 92 {
            cursor = cursor + 2;
            continue;
        }
        if q != 39 && b == 35 && cursor + 1 < text.len && text[cursor + 1] == 123 {
            let close_pos = tpl_matching_brace(text, cursor + 1);
            if close_pos < 0 {
                return text.len;
            }
            cursor = close_pos + 1;
            continue;
        }
        if b == q {
            return cursor + 1;
        }
        cursor = cursor + 1;
    }
    return text.len;
}

// Returns closing '}' byte index, or -1 if unclosed.
recursive fn tpl_matching_brace(text: const u8[:], open: i64) -> i64 {
    if open >= text.len || text[open] != 123 {
        return -1;
    }
    var depth: i64 = 1;
    var index = open + 1;
    while index < text.len {
        let b = text[index];
        if b == 39 || b == 34 || b == 96 {
            index = tpl_skip_quoted(text, index);
            continue;
        }
        if b == 37 {
            let finish = tpl_percent_literal_end(text, index);
            if finish >= 0 {
                index = finish;
                continue;
            }
        }
        if b == 35 {
            while index < text.len && text[index] != 10 {
                index = index + 1;
            }
            continue;
        }
        if b == 123 {
            depth = depth + 1;
        } else if b == 125 {
            depth = depth - 1;
            if depth == 0 {
                return index;
            }
        }
        index = index + 1;
    }
    return -1;
}

// Exact match for TemplateAttributes.placeholder_end: returns index AFTER '}', or -1 on error.
recursive fn tpl_placeholder_end(text: const u8[:], start: i64) -> i64 {
    var depth: i64 = 1;
    var quote: i64 = -1;
    var esc = false;
    var i = start + 1;
    while i < text.len {
        let b = text[i];
        if quote >= 0 {
            if esc {
                esc = false;
            } else if b == 92 {
                esc = true;
            } else if quote == 34 && b == 35 && i + 1 < text.len && text[i + 1] == 123 {
                let sub = tpl_placeholder_end(text, i + 1);
                if sub < 0 {
                    return -1;
                }
                i = sub - 1;
            } else if b == quote {
                quote = -1;
            }
        } else if b == 34 || b == 39 || b == 96 {
            quote = b;
        } else if b == 37 {
            let ending = tpl_percent_literal_end(text, i);
            if ending >= 0 {
                i = ending;
                continue;
            }
        } else if b == 35 {
            while i < text.len && text[i] != 10 {
                i = i + 1;
            }
            i = i - 1;
        } else if b == 123 {
            depth = depth + 1;
        } else if b == 125 {
            depth = depth - 1;
            if depth == 0 {
                return i + 1;
            }
        }
        i = i + 1;
    }
    return -1;
}

fn tpl_escape_literal_braces(text: const u8[:]) -> const u8[:] {
    g_tpl_out.clear();
    var i: i64 = 0;
    while i < text.len {
        let b = text[i];
        if b == 123 && i + 1 < text.len && text[i + 1] == 123 {
            // \uE000 = EE 80 80
            g_tpl_out.push(238);
            g_tpl_out.push(128);
            g_tpl_out.push(128);
            i = i + 2;
        } else if b == 125 && i + 1 < text.len && text[i + 1] == 125 {
            // \uE001 = EE 80 81
            g_tpl_out.push(238);
            g_tpl_out.push(128);
            g_tpl_out.push(129);
            i = i + 2;
        } else if b == 123 {
            let close_pos = tpl_matching_brace(text, i);
            if close_pos >= 0 {
                var k = i;
                while k <= close_pos {
                    g_tpl_out.push(text[k]);
                    k = k + 1;
                }
                i = close_pos + 1;
            } else {
                g_tpl_out.push(b);
                i = i + 1;
            }
        } else {
            g_tpl_out.push(b);
            i = i + 1;
        }
    }
    return g_tpl_out;
}

// Fast html_safe (matches TemplateExpressionParser#html_safe on already-validated templates).
fn tpl_html_safe(text: const u8[:]) -> const u8[:] {
    g_tpl_out.clear();
    var i: i64 = 0;
    while i < text.len {
        let b = text[i];
        if b == 123 {
            if i + 1 < text.len && text[i + 1] == 123 {
                g_tpl_out.push(123);
                g_tpl_out.push(123);
                i = i + 2;
                continue;
            }
            let close_pos = tpl_matching_brace(text, i);
            if close_pos < 0 {
                // Fallback sentinel: return empty? Let Ruby raise its exact error with span!
                g_tpl_out.clear();
                g_tpl_out.push(1);
                return g_tpl_out;
            }
            var k = i;
            while k <= close_pos {
                let c = text[k];
                if c == 38 {
                    g_tpl_out.push(38); g_tpl_out.push(97); g_tpl_out.push(109); g_tpl_out.push(112); g_tpl_out.push(59);
                } else if c == 34 {
                    g_tpl_out.push(38); g_tpl_out.push(113); g_tpl_out.push(117); g_tpl_out.push(111); g_tpl_out.push(116); g_tpl_out.push(59);
                } else if c == 39 {
                    g_tpl_out.push(38); g_tpl_out.push(35); g_tpl_out.push(51); g_tpl_out.push(57); g_tpl_out.push(59);
                } else if c == 60 {
                    g_tpl_out.push(38); g_tpl_out.push(108); g_tpl_out.push(116); g_tpl_out.push(59);
                } else if c == 62 {
                    g_tpl_out.push(38); g_tpl_out.push(103); g_tpl_out.push(116); g_tpl_out.push(59);
                } else {
                    g_tpl_out.push(c);
                }
                k = k + 1;
            }
            i = close_pos + 1;
        } else if b == 125 && i + 1 < text.len && text[i + 1] == 125 {
            g_tpl_out.push(125);
            g_tpl_out.push(125);
            i = i + 2;
        } else if b == 125 {
            // Let Ruby raise stray '}' error with exact span
            g_tpl_out.clear();
            g_tpl_out.push(1);
            return g_tpl_out;
        } else if b == 35 && i + 1 < text.len && text[i + 1] == 123 {
            // Let Ruby raise #{...} error with exact span
            g_tpl_out.clear();
            g_tpl_out.push(1);
            return g_tpl_out;
        } else {
            g_tpl_out.push(b);
            i = i + 1;
        }
    }
    return g_tpl_out;
}

// Emits lines: "start\tfinish\tvalue_start\tvalue_end\tquote\telement_start\ttag\tname\n"
// quote = -1 if unquoted.
fn tpl_scan_attrs(html: const u8[:]) -> const u8[:] {
    g_tpl_out.clear();
    var i: i64 = 0;
    let len = html.len;
    while i < len {
        if html[i] == 123 {
            let ending = tpl_placeholder_end(html, i);
            if ending < 0 {
                g_tpl_out.clear();
                g_tpl_out.push(1);
                return g_tpl_out;
            }
            i = ending;
            continue;
        }
        var is_open = html[i] == 60 && i + 1 < len && ((html[i + 1] >= 65 && html[i + 1] <= 90) || (html[i + 1] >= 97 && html[i + 1] <= 122));
        if !is_open {
            if html[i] == 60 && i + 3 < len && html[i + 1] == 33 && html[i + 2] == 45 && html[i + 3] == 45 {
                var ce = i + 4;
                var found = false;
                while ce + 2 < len {
                    if html[ce] == 45 && html[ce + 1] == 45 && html[ce + 2] == 62 {
                        found = true;
                        break;
                    }
                    ce = ce + 1;
                }
                if found {
                    i = ce + 3;
                } else {
                    i = len;
                }
            } else {
                i = i + 1;
            }
            continue;
        }
        let elem_start = i;
        i = i + 1;
        let tag_start = i;
        while i < len && is_tpl_attr_name_byte(html[i]) {
            i = i + 1;
        }
        let tag_end = i;
        while i < len {
            while i < len && html[i] <= 32 {
                i = i + 1;
            }
            if i >= len {
                break;
            }
            if html[i] == 62 {
                i = i + 1;
                break;
            }
            if !is_tpl_attr_name_byte(html[i]) {
                i = i + 1;
                continue;
            }
            let astart = i;
            while i < len && is_tpl_attr_name_byte(html[i]) {
                i = i + 1;
            }
            let aend = i;
            while i < len && html[i] <= 32 {
                i = i + 1;
            }
            if i >= len || html[i] != 61 {
                continue;
            }
            i = i + 1;
            while i < len && html[i] <= 32 {
                i = i + 1;
            }
            if i >= len {
                break;
            }
            var quote: i64 = -1;
            if html[i] == 34 || html[i] == 39 {
                quote = html[i];
                i = i + 1;
            }
            let vstart = i;
            while i < len {
                let vb = html[i];
                if quote >= 0 {
                    if vb == quote {
                        break;
                    }
                } else {
                    if vb <= 32 || vb == 62 {
                        break;
                    }
                }
                if vb == 123 {
                    let ending = tpl_placeholder_end(html, i);
                    if ending < 0 {
                        g_tpl_out.clear();
                        g_tpl_out.push(1);
                        return g_tpl_out;
                    }
                    i = ending;
                } else {
                    i = i + 1;
                }
            }
            let vend = i;
            if quote >= 0 && i < len {
                i = i + 1;
            }
            out_push_u64(g_tpl_out, astart);
            g_tpl_out.push(9);
            out_push_u64(g_tpl_out, i);
            g_tpl_out.push(9);
            out_push_u64(g_tpl_out, vstart);
            g_tpl_out.push(9);
            out_push_u64(g_tpl_out, vend);
            g_tpl_out.push(9);
            out_push_u64(g_tpl_out, quote);
            g_tpl_out.push(9);
            out_push_u64(g_tpl_out, elem_start);
            g_tpl_out.push(9);
            out_push_slice(g_tpl_out, html, tag_start, tag_end);
            g_tpl_out.push(9);
            out_push_slice(g_tpl_out, html, astart, aend);
            g_tpl_out.push(10);
        }
    }
    return g_tpl_out;
}
