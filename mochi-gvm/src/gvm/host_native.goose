// Interpreter-owned host methods and their byte-oriented C bindings.
namespace vm;

import ffi;

import.abi;

extern fn mochi_queue_fetch(line: const u8[:]) -> bool;

extern fn mochi_host_sync(clock_call: bool, json: const u8[:]) -> bool;

extern fn mochi_host_reply_address() -> u64;

extern fn mochi_host_error_address() -> u64;

fn host_native_error(message: const u8[:]) -> MrbValue {
    g_abi_host_error.clear();
    g_abi_host_error.append(message);
    return NATIVE_FAIL;
}

fn host_bridge_error() -> MrbValue {
    let message = ffi::cstr(mochi_host_error_address());
    return host_native_error(message);
}

fn host_instance_text(instance: MrbValue) -> u8[>..] {
    var text: u8[>..] = [];
    format(text, instance);
    return text;
}

fn host_fetch_method(cancel: bool, args: MrbValue[:]) -> MrbValue {
    let owner = abi_current_self();
    if cancel {
        if owner == 0 || args.len != 1 || !mrb_is_fixnum(args[0]) || mrb_fixnum_value(args[0]) <= 0 {
            return mrb_false();
        }
        let instance = abi_make_scratch_string(host_instance_text(owner));
        let line = abi_fetch_cancel_json(mrb_fixnum_value(args[0]), instance);
        if line.len == 0 {
            return mrb_false();
        }
        if !mochi_queue_fetch(line) {
            return host_bridge_error();
        }
        return mrb_true();
    }
    if args.len < 2 || !abi_is_string(args[0]) {
        return mrb_fixnum(-1);
    }
    var instance = args[0];
    var url = args[1];
    var callback = mrb_nil();
    var options = mrb_nil();
    if args.len >= 3 && abi_is_string(args[2]) {
        callback = args[2];
    } else {
        if owner == 0 {
            return mrb_fixnum(-1);
        }
        instance = abi_make_scratch_string(host_instance_text(owner));
        url = args[0];
        callback = args[1];
        if args.len >= 3 {
            options = args[2];
        }
    }
    let id = g_fetch_request_id;
    let line = abi_fetch_request_json(id, instance, url, callback, options);
    if line.len == 0 {
        return mrb_fixnum(-1);
    }
    if !mochi_queue_fetch(line) {
        return host_bridge_error();
    }
    g_fetch_request_id += 1;
    return mrb_fixnum(id);
}

var g_fetch_request_id: i64 = 1;
var g_capability_request_id: i64 = 1;

fn host_emit_method(child: bool, args: MrbValue[:]) -> MrbValue {
    if args.len == 0 || !abi_is_string(args[0]) || abi_string_bytes(args[0]).len == 0
        || (!child && abi_string_bytes(args[0]).len > 128) {
        if child {
            return mrb_fixnum(-1);
        }
        return host_native_error("Mochi.emit requires an event name of 1 to 128 bytes");
    }
    if args.len >= 2 && (!abi_is_hash(args[1]) || (!child && !event_payload_valid(g_abi_machine, args[1]))) {
        if child {
            return mrb_fixnum(-1);
        }
        return host_native_error("Mochi.emit payload must be a bounded Hash of transportable values");
    }
    let owner = abi_current_self();
    if owner == 0 {
        return mrb_fixnum(-1);
    }
    var line: u8[>..] = [];
    if child {
        line.append("{\"__child_event\":");
    } else {
        line.append("{\"__host\":\"event_publish\",\"event\":");
    }
    line.append(abi_value_json(args[0]));
    line.append(",\"instance\":\"");
    format(line, owner);
    line.append("\",\"payload\":");
    if args.len >= 2 {
        line.append(abi_value_json(args[1]));
    } else if child {
        line.append("{}");
    } else {
        line.append("null");
    }
    line.append("}\n");
    if !host_queue_command(line) {
        return host_bridge_error();
    }
    return mrb_fixnum(0);
}

extern fn mochi_queue_commands(pending: const u8[:], line: const u8[:]) -> bool;

fn host_queue_command(line: const u8[:]) -> bool {
    if !mochi_queue_commands(host_outbox_bytes(), line) {
        return false;
    }
    host_clear_outbox();
    return true;
}

fn host_async_method(args: MrbValue[:]) -> MrbValue {
    if args.len < 4 {
        return host_native_error("host_async requires a capability, operation, arguments, and callback");
    }
    let owner = abi_current_self();
    if owner == 0 {
        return host_native_error("host_async must run inside a component");
    }
    let instance = abi_make_scratch_string(host_instance_text(owner));
    let id = g_capability_request_id;
    let line = abi_capability_request_json(id, instance, args[0], args[1], args[2], args[3]);
    if line.len == 0 {
        return host_native_error(abi_last_error());
    }
    if !host_queue_command(line) {
        return host_bridge_error();
    }
    g_capability_request_id += 1;
    return mrb_fixnum(id);
}

fn host_sync_method(name: u8[:], args: MrbValue[:]) -> MrbValue {
    let clock_call = name == "time_now";
    if clock_call && args.len != 0 {
        return host_native_error("Time.now takes no arguments");
    }
    var json: u8[>..] = [];
    json.push('[');
    if !clock_call {
        if args.len == 0 {
            return host_native_error("format value is required");
        }
        json.push('"');
        json.append(name[7..]);
        json.push('"');
        for index in min(args.len, 2) {
            json.push(',');
            json.append(abi_value_json(args[index]));
        }
    }
    json.push(']');
    if !mochi_host_sync(clock_call, json) {
        return host_bridge_error();
    }
    let envelope = ffi::cstr(mochi_host_reply_address());
    let result = abi_host_result(envelope);
    if abi_has_error() {
        return host_native_error(abi_last_error());
    }
    return result;
}

struct DownloadSpan {
    start: i32,
    length: i32,
    scratch: i32,
}

extern fn mochi_save_download(
    owner: u64, filename: const u8[:], mime: const u8[:],
    spans: const DownloadSpan[:], state: const u8[:], scratch: const u8[:]
) -> bool;

fn host_download_method(machine: Vm&, args: MrbValue[:]) -> MrbValue {
    if args.len != 3 || !abi_is_string(args[0]) || !abi_is_string(args[1]) {
        return host_native_error("download: filename and content type must be Strings");
    }
    let filename = abi_string_bytes(args[0]);
    let mime = abi_string_bytes(args[1]);
    if filename.len < 1 || filename.len > 255 || mime.len < 1 || mime.len > 127 {
        return host_native_error("download: filename or content type exceeds metadata limits");
    }
    let count = abi_download_part_count(args[2]);
    if count < 0 || count > 1024 {
        return host_native_error("download: content must be a String or at most 1024 String parts");
    }
    var spans: DownloadSpan[>..] = [];
    for index in count {
        let part = abi_download_part(args[2], index);
        if !abi_is_string(part) {
            return host_native_error("download: every part must be a String");
        }
        let bytes = abi_string_bytes(part);
        var span = DownloadSpan {
            start: 0,
            length: bytes.len as i32,
            scratch: 0
        };
        if mrb_is_scratch(part) {
            span.scratch = 1;
            span.start = machine.scratch.blob.range_index(bytes) as i32;
        } else {
            span.start = machine.pool.blob.range_index(bytes) as i32;
        }
        spans.push(span);
    }
    if !mochi_save_download(abi_current_self(), filename, mime, spans, machine.pool.blob, machine.scratch.blob) {
        return host_bridge_error();
    }
    return mrb_true();
}

let HOST_NATIVE_BASE: u32 = 0x80000000;
let HOST_METHOD_COUNT = 10;

fn host_method_name(index: i64) -> const u8[:] {
    return match index {
        0 => "download",
        1 => "fetch",
        2 => "cancel_fetch",
        3 => "emit",
        4 => "emit_child",
        5 => "host_async",
        6 => "format_number",
        7 => "format_date",
        8 => "format_timestamp",
        9 => "time_now",
        _ => "",
    };
}

export fn goose_vm_register_host_methods(class_id: u32) -> bool {
    for index in HOST_METHOD_COUNT {
        if abi_define_native(class_id, abi_intern(host_method_name(index)), HOST_NATIVE_BASE + index as u32) != 0 {
            return false;
        }
    }
    return true;
}

fn vm_invoke_native(machine: Vm&, id: u32, receiver: MrbValue, args: const MrbValue[:]) -> MrbValue {
    if id < HOST_NATIVE_BASE {
        for index in args.len {
            goose_abi_native_set_arg(index, args[index]);
        }
        return goose_abi_native_call(id, receiver, args.len);
    }
    let index = id - HOST_NATIVE_BASE;
    if index >= HOST_METHOD_COUNT {
        return NATIVE_FAIL;
    }
    let name = host_method_name(index);
    if name == "download" {
        return host_download_method(machine, args);
    }
    if name == "fetch" || name == "cancel_fetch" {
        return host_fetch_method(name == "cancel_fetch", args);
    }
    if name == "emit" || name == "emit_child" {
        return host_emit_method(name == "emit_child", args);
    }
    if name == "host_async" {
        return host_async_method(args);
    }
    return host_sync_method(name, args);
}
