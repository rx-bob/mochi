/*
 * In-process mrbc C bridge for Mochi's Spinel compiler binary.
 * Links against build_wasm/mruby/src/build/mochi-v2-host/lib/libmruby_core.a
 * so compiling Ruby sources to RITE0400 bytecode avoids fork/exec and tempfiles.
 * Produces byte-for-byte identical output to the mochi-v2-host mrbc binary.
 */
#include <mruby.h>
#include <mruby/compile.h>
#include <mruby/dump.h>
#include <mruby/proc.h>

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

extern int mrb_dump_irep(mrb_state *mrb, const mrb_irep *irep, uint8_t flags, uint8_t **bin, size_t *bin_size);
extern const char *mochi_prism_gvm_prepare_blanked(const char *source, size_t len);

void mrb_init_mrblib(mrb_state *mrb) {
    (void)mrb;
}

void mrb_init_mrbgems(mrb_state *mrb) {
    (void)mrb;
}

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define MOCHI_MRBC_TLS _Thread_local
#else
#define MOCHI_MRBC_TLS
#endif

static mrb_state *g_mrb = NULL;
static MOCHI_MRBC_TLS char g_mrbc_err[4096];

static mrb_state *ensure_mrb_state(void) {
    if (!g_mrb) {
        g_mrb = mrb_open_core();
    }
    return g_mrb;
}

/* ---- Exact C port of Mochi::RiteVerifier ---- */

static uint16_t rv_u16_be(const uint8_t *p, size_t off) {
    return (uint16_t)(((uint16_t)p[off] << 8) | (uint16_t)p[off + 1]);
}

static uint32_t rv_u32_be(const uint8_t *p, size_t off) {
    return ((uint32_t)p[off] << 24) | ((uint32_t)p[off + 1] << 16) |
           ((uint32_t)p[off + 2] << 8) | ((uint32_t)p[off + 3]);
}

static int rv_opcode_length(uint8_t op) {
    static const int8_t lengths[128] = {
        /* 0-15   */ 1, 3, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 4, 6,
        /* 16-31  */ 3, 2, 2, 2, 2, 0, 0, 0, 0, 3, 3, 0, 0, 3, 3, 3,
        /* 32-47  */ 0, 4, 4, 2, 3, 2, 3, 4, 4, 4, 3, 0, 0, 0, 0, 4,
        /* 48-63  */ 3, 4, 4, 3, 4, 0, 0, 0, 0, 4, 0, 0, 0, 2, 0, 1,
        /* 64-79  */ 1, 1, 1, 0, 0, 2, 3, 2, 3, 4, 4, 2, 2, 2, 2, 2,
        /* 80-95  */ 2, 2, 3, 4, 2, 3, 0, 4, 0, 0, 0, 3, 3, 2, 3, 3,
        /* 96-111 */ 2, 0, 3, 3, 0, 0, 0, 3, 3, 3, 3, 4, 4, 0, 0, 0,
        /* 112-127*/ 2, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0
    };
    if (op >= 128) return 0;
    return lengths[op];
}

static const char *rv_opcode_name(uint8_t op) {
    switch (op) {
        case 21: return "OP_GETGV";
        case 22: return "OP_SETGV";
        case 23: return "OP_GETSV";
        case 24: return "OP_SETSV";
        case 27: return "OP_GETCV";
        case 28: return "OP_SETCV";
        case 32: return "OP_SETMCNST";
        case 43: return "OP_EXCEPT";
        case 44: return "OP_RESCUE";
        case 45: return "OP_RAISEIF";
        case 46: return "OP_MATCHERR";
        case 53: return "OP_CALL";
        case 54: return "OP_BLKCALL";
        case 55: return "OP_SUPER";
        case 56: return "OP_ARGARY";
        case 58: return "OP_KEY_P";
        case 59: return "OP_KEYEND";
        case 60: return "OP_KARG";
        case 62: return "OP_RETURN_BLK";
        case 67: return "OP_BREAK";
        case 68: return "OP_BLKPUSH";
        case 86: return "OP_ARYSPLAT";
        case 88: return "OP_ASET";
        case 89: return "OP_APOST";
        case 90: return "OP_INTERN";
        case 97: return "OP_LAMBDA";
        case 100: return "OP_RANGE_INC";
        case 101: return "OP_RANGE_EXC";
        case 102: return "OP_OCLASS";
        case 109: return "OP_ALIAS";
        case 110: return "OP_UNDEF";
        case 111: return "OP_SCLASS";
        case 112: return "OP_TCLASS";
        case 113: return "OP_DEBUG";
        case 114: return "OP_ERR";
        case 115: return "OP_EXT1";
        case 116: return "OP_EXT2";
        case 117: return "OP_EXT3";
        default: return NULL;
    }
}

static void rv_set_error(const char *kind, int irep_index, size_t pc, const char *msg) {
    snprintf(g_mrbc_err, sizeof(g_mrbc_err), "%s\t%d\t%zu\t%s", kind, irep_index, pc, msg);
}

static int rv_validate_def_ops(uint8_t op, uint32_t a, uint32_t b, uint32_t registers, uint32_t children, int irep_index, size_t pc) {
    int valid = 0;
    if (op == 99) valid = (a > 0 && a < registers && b < children);
    else if (op == 106) valid = (a + 1 < registers);
    else if (op == 112) valid = (a < registers);
    else if (op == 108) valid = (a < registers && b < children);
    else if (op == 107) valid = (a <= registers && b < children);
    else valid = (a < registers && b < children);
    if (!valid) {
        char msg[256];
        snprintf(msg, sizeof(msg),
                 "Invalid method-definition operand %u/%u/%u with %u registers and %u children (IREP #%d at pc=%zu)",
                 (unsigned)op, (unsigned)a, (unsigned)b, (unsigned)registers, (unsigned)children, irep_index, pc);
        rv_set_error("VERIFY", irep_index, pc, msg);
        return -1;
    }
    return 0;
}

static int rv_verify_iseq(const uint8_t *iseq, size_t len, int index, uint32_t registers, uint32_t children) {
    size_t pc = 0;
    while (pc < len) {
        uint8_t op = iseq[pc];
        if (op == 115 || op == 116 || op == 117) {
            if (pc + 1 >= len) {
                rv_set_error("VERIFY", index, pc, "Truncated extension opcode");
                return -1;
            }
            uint8_t ext = iseq[pc + 1];
            if (ext != 99 && ext != 106 && ext != 112) {
                const char *name = rv_opcode_name(ext);
                char msg[128];
                if (name) snprintf(msg, sizeof(msg), "extended %s", name);
                else snprintf(msg, sizeof(msg), "extended OP_UNKNOWN_%u", (unsigned)ext);
                rv_set_error("UNSUPPORTED", index, pc, msg);
                return -2;
            }
            size_t a_w = (op == 115 || op == 117) ? 2 : 1;
            size_t b_w = (ext == 112) ? 0 : ((op == 116 || op == 117) ? 2 : 1);
            size_t at = pc + 2;
            if (at + a_w + b_w > len) {
                rv_set_error("VERIFY", index, pc, "Truncated extension operands");
                return -1;
            }
            uint32_t a = (a_w == 1) ? iseq[at] : rv_u16_be(iseq, at);
            uint32_t b = (b_w == 0) ? 0 : ((b_w == 1) ? iseq[at + a_w] : rv_u16_be(iseq, at + a_w));
            if (rv_validate_def_ops(ext, a, b, registers, children, index, pc) != 0) return -1;
            pc = at + a_w + b_w;
            continue;
        }
        int length = rv_opcode_length(op);
        if (length == 0) {
            const char *name = rv_opcode_name(op);
            char name_buf[64];
            if (!name) {
                snprintf(name_buf, sizeof(name_buf), "OP_UNKNOWN_%u", (unsigned)op);
                name = name_buf;
            }
            char msg[192];
            if (op == 43 || op == 44 || op == 45) {
                snprintf(msg, sizeof(msg), "rescue/ensure (%s)", name);
            } else if (op == 62) {
                snprintf(msg, sizeof(msg), "nonlocal block return (%s)", name);
            } else if (op == 67) {
                snprintf(msg, sizeof(msg), "block break (%s)", name);
            } else if (op == 100 || op == 101) {
                snprintf(msg, sizeof(msg), "Range expressions (%s); use array[start, length] for array slicing", name);
            } else {
                snprintf(msg, sizeof(msg), "%s", name);
            }
            rv_set_error("UNSUPPORTED", index, pc, msg);
            return -2;
        }
        if (pc + (size_t)length > len) {
            rv_set_error("VERIFY", index, pc, "Truncated instruction");
            return -1;
        }
        if (op == 99 || op == 106 || op == 112) {
            uint32_t a = iseq[pc + 1];
            uint32_t b = (op == 112) ? 0 : iseq[pc + 2];
            if (rv_validate_def_ops(op, a, b, registers, children, index, pc) != 0) return -1;
        } else if (op == 107) {
            uint32_t a = iseq[pc + 1];
            uint32_t child = iseq[pc + 3];
            if (rv_validate_def_ops(107, a, child, registers, children, index, pc) != 0) return -1;
        }
        pc += (size_t)length;
    }
    return 0;
}

static int rv_verify_irep(const uint8_t *bytes, size_t cursor, size_t section_end, int index, size_t *out_cursor, int *out_next_index) {
    if (cursor + 16 > section_end) {
        rv_set_error("VERIFY", index, 0, "Truncated IREP header");
        return -1;
    }
    uint32_t size = rv_u32_be(bytes, cursor);
    uint16_t registers = rv_u16_be(bytes, cursor + 6);
    uint16_t children = rv_u16_be(bytes, cursor + 8);
    uint16_t catches = rv_u16_be(bytes, cursor + 10);
    uint32_t length = rv_u32_be(bytes, cursor + 12);
    if (size < 16 || size > section_end - cursor || length > size - 16) {
        rv_set_error("VERIFY", index, 0, "Invalid IREP length");
        return -1;
    }
    int rc = rv_verify_iseq(bytes + cursor + 16, length, index, registers, children);
    if (rc != 0) return rc;
    if (catches > 0) {
        rv_set_error("UNSUPPORTED", index, 0, "rescue/ensure handlers");
        return -2;
    }
    size_t at = cursor + size;
    int next_index = index + 1;
    for (uint16_t i = 0; i < children; i++) {
        rc = rv_verify_irep(bytes, at, section_end, next_index, &at, &next_index);
        if (rc != 0) return rc;
    }
    *out_cursor = at;
    *out_next_index = next_index;
    return 0;
}

static int rv_verify_rite(const uint8_t *bytes, size_t len) {
    if (len < 20 || memcmp(bytes, "RITE0400", 8) != 0) {
        rv_set_error("VERIFY", 0, 0, "Invalid RITE0400 header");
        return -1;
    }
    size_t offset = 20;
    while (offset + 8 <= len) {
        uint32_t size = rv_u32_be(bytes, offset + 4);
        if (size < 8 || size > len - offset) {
            rv_set_error("VERIFY", 0, 0, "Invalid RITE section");
            return -1;
        }
        if (memcmp(bytes + offset, "IREP", 4) == 0) {
            if (size < 12) {
                rv_set_error("VERIFY", 0, 0, "Truncated IREP section");
                return -1;
            }
            size_t at = 0;
            int next_index = 0;
            int rc = rv_verify_irep(bytes, offset + 12, offset + size, 0, &at, &next_index);
            if (rc != 0) return rc;
            if (at != offset + size) {
                rv_set_error("VERIFY", 0, 0, "Invalid IREP section length");
                return -1;
            }
            return 0;
        }
        offset += size;
    }
    rv_set_error("VERIFY", 0, 0, "Missing IREP section");
    return -1;
}

/*
 * Returns:
 *   0  -> OK, .chi (header-stripped RITE0400) written to output_path
 *  -1  -> syntax / compile / dump / io error (see mochi_mrbc_last_error())
 *  -2  -> RiteVerifier::Unsupported (see mochi_mrbc_last_error())
 *  -3  -> RiteVerifier structural error (see mochi_mrbc_last_error())
 */
int mochi_mrbc_compile_to_chi(
    const char *source,
    size_t source_len,
    const char *source_name,
    const char *output_path,
    int verify
) {
    g_mrbc_err[0] = '\0';
    mrb_state *mrb = ensure_mrb_state();
    if (!mrb) {
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "SYNTAX\t0\t0\tInvalid mrb_state");
        return -1;
    }

    int ai = mrb_gc_arena_save(mrb);
    mrb_ccontext *cxt = mrb_ccontext_new(mrb);
    if (!cxt) {
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "SYNTAX\t0\t0\tOut of memory allocating mrb_ccontext");
        return -1;
    }
    cxt->no_exec = TRUE;
    cxt->capture_errors = TRUE;
    mrb_ccontext_filename(mrb, cxt, source_name && source_name[0] ? source_name : "(source)");

    struct mrb_parser_state *p = mrb_parse_nstring(mrb, source ? source : "", source_len, cxt);
    if (!p) {
        mrb_ccontext_free(mrb, cxt);
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "SYNTAX\t0\t0\tmrbc parser failed");
        return -1;
    }
    if (p->nerr > 0) {
        size_t pos = 0;
        const char *fname = source_name && source_name[0] ? source_name : "(source)";
        for (size_t i = 0; i < p->nerr && i < 10 && pos < sizeof(g_mrbc_err) - 1; i++) {
            const struct mrb_parser_message *msg = &p->error_buffer[i];
            int n = snprintf(g_mrbc_err + pos, sizeof(g_mrbc_err) - pos,
                             "%s:%u:%d: %s\n", fname, (unsigned)msg->lineno, msg->column,
                             msg->message ? msg->message : "syntax error");
            if (n > 0) {
                pos += ((size_t)n < sizeof(g_mrbc_err) - pos) ? (size_t)n : (sizeof(g_mrbc_err) - pos - 1);
            }
        }
        mrb_parser_free(p);
        mrb_ccontext_free(mrb, cxt);
        mrb_gc_arena_restore(mrb, ai);
        return -1;
    }

    struct RProc *proc = mrb_generate_code(mrb, p);
    mrb_parser_free(p);
    mrb_ccontext_free(mrb, cxt);
    if (!proc || !proc->body.irep) {
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "mrbc codegen failed");
        return -1;
    }

    uint8_t *bin = NULL;
    size_t bin_size = 0;
    int dump_rc = mrb_dump_irep(mrb, proc->body.irep, 0, &bin, &bin_size);
    if (dump_rc != MRB_DUMP_OK || !bin) {
        if (bin) mrb_free(mrb, bin);
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "mrbc dump failed (%d)", dump_rc);
        return -1;
    }

    if (verify) {
        int vrc = rv_verify_rite(bin, bin_size);
        if (vrc != 0) {
            mrb_free(mrb, bin);
            mrb_gc_arena_restore(mrb, ai);
            return (vrc == -2) ? -2 : -3;
        }
    }

    const size_t header_len = 10; /* "RITE0400\0\0" */
    if (bin_size <= header_len || memcmp(bin, "RITE0400\0\0", header_len) != 0) {
        mrb_free(mrb, bin);
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "invalid RITE header");
        return -1;
    }

    int fd = open(output_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        mrb_free(mrb, bin);
        mrb_gc_arena_restore(mrb, ai);
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "cannot open output file: %s", output_path);
        return -1;
    }
    const uint8_t *payload = bin + header_len;
    size_t remaining = bin_size - header_len;
    int io_err = 0;
    while (remaining > 0) {
        ssize_t w = write(fd, payload, remaining);
        if (w < 0) {
            if (errno == EINTR) continue;
            io_err = 1;
            break;
        }
        payload += (size_t)w;
        remaining -= (size_t)w;
    }
    int close_rc = close(fd);
    mrb_free(mrb, bin);
    mrb_gc_arena_restore(mrb, ai);
    if (io_err || close_rc != 0) {
        snprintf(g_mrbc_err, sizeof(g_mrbc_err), "short write to output file: %s", output_path);
        return -1;
    }
    return 0;
}

const char *mochi_mrbc_last_error(void) {
    return g_mrbc_err;
}

int mochi_mrbc_ensure_init(void) {
    return ensure_mrb_state() ? 1 : 0;
}

/* ---- Parallel fork-pool batch compiler (copy-on-write mrb_state*) ---- */

typedef struct mochi_mrbc_item {
    char *source;
    size_t source_len;
    char *source_name;
    char *output_path;
    int prepare_gvm;
} mochi_mrbc_item_t;

typedef struct mochi_mrbc_shared_err {
    volatile int has_err;
    int item_index;
    int rc;
    char msg[4096];
} mochi_mrbc_shared_err_t;

static mochi_mrbc_item_t *g_batch_items = NULL;
static size_t g_batch_count = 0;
static size_t g_batch_cap = 0;
static int g_batch_err_index = -1;
static int g_batch_err_code = 0;
static char g_batch_err_msg[4096];

void mochi_mrbc_batch_reset(void) {
    for (size_t i = 0; i < g_batch_count; i++) {
        free(g_batch_items[i].source);
        free(g_batch_items[i].source_name);
        free(g_batch_items[i].output_path);
    }
    g_batch_count = 0;
    g_batch_err_index = -1;
    g_batch_err_code = 0;
    g_batch_err_msg[0] = '\0';
}

int mochi_mrbc_batch_add(
    const char *source,
    size_t source_len,
    const char *source_name,
    const char *output_path,
    int prepare_gvm
) {
    if (g_batch_count == g_batch_cap) {
        size_t next_cap = g_batch_cap ? g_batch_cap * 2 : 64;
        mochi_mrbc_item_t *next = (mochi_mrbc_item_t *)realloc(g_batch_items, next_cap * sizeof(mochi_mrbc_item_t));
        if (!next) return -1;
        g_batch_items = next;
        g_batch_cap = next_cap;
    }
    char *src_copy = (char *)malloc(source_len + 1);
    if (!src_copy) return -1;
    if (source && source_len > 0) memcpy(src_copy, source, source_len);
    src_copy[source_len] = '\0';

    const char *sn = source_name ? source_name : "(source)";
    size_t sn_len = strlen(sn);
    char *sn_copy = (char *)malloc(sn_len + 1);
    if (!sn_copy) { free(src_copy); return -1; }
    memcpy(sn_copy, sn, sn_len + 1);

    const char *op = output_path ? output_path : "";
    size_t op_len = strlen(op);
    char *op_copy = (char *)malloc(op_len + 1);
    if (!op_copy) { free(src_copy); free(sn_copy); return -1; }
    memcpy(op_copy, op, op_len + 1);

    mochi_mrbc_item_t *item = &g_batch_items[g_batch_count++];
    item->source = src_copy;
    item->source_len = source_len;
    item->source_name = sn_copy;
    item->output_path = op_copy;
    item->prepare_gvm = prepare_gvm;
    return 0;
}

static int compile_batch_item(const mochi_mrbc_item_t *item, int verify) {
    const char *src = item->source;
    size_t slen = item->source_len;
    if (item->prepare_gvm) {
        const char *prepared = mochi_prism_gvm_prepare_blanked(src, slen);
        if (!prepared) {
            snprintf(g_mrbc_err, sizeof(g_mrbc_err), "prism prepare failed");
            return -1;
        }
        if (strncmp(prepared, "REDO\t", 5) == 0) {
            snprintf(g_mrbc_err, sizeof(g_mrbc_err), "%s", prepared + 5);
            return -4;
        }
        if (strncmp(prepared, "OK\n", 3) == 0) {
            src = prepared + 3;
            slen = item->source_len;
        } else {
            src = prepared;
            slen = strlen(src);
        }
    }
    return mochi_mrbc_compile_to_chi(src, slen, item->source_name, item->output_path, verify);
}

static int batch_len_cmp(const void *a, const void *b) {
    size_t ia = *(const size_t *)a;
    size_t ib = *(const size_t *)b;
    size_t la = g_batch_items[ia].source_len;
    size_t lb = g_batch_items[ib].source_len;
    if (lb > la) return 1;
    if (lb < la) return -1;
    return (ia < ib) ? -1 : (ia > ib ? 1 : 0);
}

static int detect_worker_count(int max_workers, size_t count) {
    if (count < 4 || max_workers <= 1) return 1;
    long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
    int w = (ncpu > 0) ? (int)ncpu : 4;
    if (w > max_workers) w = max_workers;
    if ((size_t)w > count) w = (int)count;
    return (w < 1) ? 1 : w;
}

static pid_t g_batch_pids[32];
static int g_batch_forked = 0;
static int g_batch_expected = 0;
static int g_batch_verify = 1;
static int g_batch_started = 0;
static int g_batch_sync_done = 0;
static int g_batch_sync_rc = 0;
static mochi_mrbc_shared_err_t *g_batch_shared = NULL;

int mochi_mrbc_batch_start(int max_workers, int verify) {
    g_batch_err_index = -1;
    g_batch_err_code = 0;
    g_batch_err_msg[0] = '\0';
    g_batch_forked = 0;
    g_batch_expected = 0;
    g_batch_verify = verify;
    g_batch_started = 0;
    g_batch_sync_done = 0;
    g_batch_sync_rc = 0;
    g_batch_shared = NULL;
    if (g_batch_count == 0) {
        g_batch_sync_done = 1;
        g_batch_sync_rc = 0;
        return 0;
    }

    if (!ensure_mrb_state()) {
        g_batch_err_index = 0;
        g_batch_err_code = -1;
        snprintf(g_batch_err_msg, sizeof(g_batch_err_msg), "Invalid mrb_state");
        g_batch_sync_done = 1;
        g_batch_sync_rc = -1;
        return -1;
    }

    int nworkers = detect_worker_count(max_workers, g_batch_count);
    if (nworkers == 1) {
        for (size_t i = 0; i < g_batch_count; i++) {
            int rc = compile_batch_item(&g_batch_items[i], verify);
            if (rc != 0) {
                g_batch_err_index = (int)i;
                g_batch_err_code = rc;
                snprintf(g_batch_err_msg, sizeof(g_batch_err_msg), "%s", g_mrbc_err);
                g_batch_sync_done = 1;
                g_batch_sync_rc = rc;
                return rc;
            }
        }
        g_batch_sync_done = 1;
        g_batch_sync_rc = 0;
        return 0;
    }

    /* LPT greedy bin-packing by source length so workers finish evenly. */
    size_t *order = (size_t *)malloc(g_batch_count * sizeof(size_t));
    int *assign = (int *)malloc(g_batch_count * sizeof(int));
    size_t *load = (size_t *)calloc((size_t)nworkers, sizeof(size_t));
    if (!order || !assign || !load) {
        free(order); free(assign); free(load);
        return mochi_mrbc_batch_start(1, verify);
    }
    for (size_t i = 0; i < g_batch_count; i++) order[i] = i;
    qsort(order, g_batch_count, sizeof(size_t), batch_len_cmp);
    for (size_t k = 0; k < g_batch_count; k++) {
        size_t idx = order[k];
        int best = 0;
        for (int w = 1; w < nworkers; w++) {
            if (load[w] < load[best]) best = w;
        }
        assign[idx] = best;
        load[best] += g_batch_items[idx].source_len + 1024;
    }

    mochi_mrbc_shared_err_t *shared = (mochi_mrbc_shared_err_t *)mmap(
        NULL, sizeof(mochi_mrbc_shared_err_t), PROT_READ | PROT_WRITE,
        MAP_SHARED | MAP_ANONYMOUS, -1, 0
    );
    if (shared == MAP_FAILED) {
        free(order); free(assign); free(load);
        return mochi_mrbc_batch_start(1, verify);
    }
    memset(shared, 0, sizeof(*shared));

    fflush(NULL);
    if (nworkers > 32) nworkers = 32;
    int forked = 0;
    for (int w = 0; w < nworkers; w++) {
        pid_t pid = fork();
        if (pid < 0) break;
        if (pid == 0) {
            for (size_t i = 0; i < g_batch_count; i++) {
                if (assign[i] != w) continue;
                if (shared->has_err) _exit(1);
                int rc = compile_batch_item(&g_batch_items[i], verify);
                if (rc != 0) {
                    if (__sync_bool_compare_and_swap(&shared->has_err, 0, 1)) {
                        shared->item_index = (int)i;
                        shared->rc = rc;
                        snprintf(shared->msg, sizeof(shared->msg), "%s", g_mrbc_err);
                    }
                    _exit(1);
                }
            }
            _exit(0);
        }
        g_batch_pids[forked++] = pid;
    }

    free(order);
    free(assign);
    free(load);

    g_batch_forked = forked;
    g_batch_expected = nworkers;
    g_batch_shared = shared;
    g_batch_started = 1;
    return 0;
}

int mochi_mrbc_batch_run(int max_workers, int verify);

int mochi_mrbc_batch_wait(void) {
    if (g_batch_sync_done) {
        g_batch_sync_done = 0;
        return g_batch_sync_rc;
    }
    if (!g_batch_started) return 0;
    g_batch_started = 0;

    int any_fail = 0;
    for (int w = 0; w < g_batch_forked; w++) {
        int status = 0;
        pid_t wp;
        do { wp = waitpid(g_batch_pids[w], &status, 0); } while (wp < 0 && errno == EINTR);
        if (wp < 0 || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
            any_fail = 1;
        }
    }

    mochi_mrbc_shared_err_t *shared = g_batch_shared;
    g_batch_shared = NULL;
    if (shared && shared->has_err) {
        g_batch_err_index = shared->item_index;
        g_batch_err_code = shared->rc;
        snprintf(g_batch_err_msg, sizeof(g_batch_err_msg), "%s", shared->msg);
        int rc = shared->rc;
        munmap(shared, sizeof(*shared));
        return rc;
    }
    if (shared) munmap(shared, sizeof(*shared));
    if (g_batch_forked < g_batch_expected || any_fail) {
        return mochi_mrbc_batch_run(1, g_batch_verify);
    }
    return 0;
}

int mochi_mrbc_batch_run(int max_workers, int verify) {
    mochi_mrbc_batch_start(max_workers, verify);
    return mochi_mrbc_batch_wait();
}

int mochi_mrbc_batch_error_index(void) {
    return g_batch_err_index;
}

int mochi_mrbc_batch_error_code(void) {
    return g_batch_err_code;
}

const char *mochi_mrbc_batch_error_msg(void) {
    return g_batch_err_msg;
}
