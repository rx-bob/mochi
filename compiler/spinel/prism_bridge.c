/*
 * Spinel libprism AST C bridge for Mochi's Ruby compiler (`prism_adapter.rb`).
 * Links only against Spinel's bundled libprism and libc.
 */
#include <prism.h>

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define MOCHI_PM_TLS _Thread_local
#else
#define MOCHI_PM_TLS
#endif

typedef struct mochi_prism_tree {
    pm_parser_t parser;
    pm_options_t options;
    pm_node_t *root;
    uint8_t *source;
    size_t source_len;
    pm_comment_t **comments;
    int comment_count;
    pm_diagnostic_t **errors;
    int error_count;
} mochi_prism_tree_t;

enum mochi_prism_loc_kind {
    MOCHI_PM_LOC_NONE = 0,
    MOCHI_PM_LOC_OPENING = 1,
    MOCHI_PM_LOC_CLOSING = 2,
    MOCHI_PM_LOC_OPERATOR = 3,
    MOCHI_PM_LOC_MESSAGE = 4,
    MOCHI_PM_LOC_NAME = 5,
    MOCHI_PM_LOC_CONTENT = 6,
    MOCHI_PM_LOC_VALUE = 7,
    MOCHI_PM_LOC_EQUAL = 8,
    MOCHI_PM_LOC_CALL_OPERATOR = 9,
    MOCHI_PM_LOC_INHERITANCE_OPERATOR = 10,
    MOCHI_PM_LOC_IF_KEYWORD = 11,
    MOCHI_PM_LOC_END_KEYWORD = 12,
    MOCHI_PM_LOC_KEYWORD = 13,
    MOCHI_PM_LOC_LPAREN = 14,
    MOCHI_PM_LOC_RPAREN = 15
};

enum mochi_prism_field_kind {
    MOCHI_PM_FIELD_NONE = 0,
    MOCHI_PM_FIELD_STATEMENTS = 1,
    MOCHI_PM_FIELD_BODY = 2,
    MOCHI_PM_FIELD_RECEIVER = 3,
    MOCHI_PM_FIELD_SUPERCLASS = 4,
    MOCHI_PM_FIELD_CONSTANT_PATH = 5,
    MOCHI_PM_FIELD_EXPRESSION = 6,
    MOCHI_PM_FIELD_PARAMETERS = 7,
    MOCHI_PM_FIELD_ARGUMENTS = 8,
    MOCHI_PM_FIELD_BLOCK = 9,
    MOCHI_PM_FIELD_VALUE = 10,
    MOCHI_PM_FIELD_KEY = 11,
    MOCHI_PM_FIELD_PARENT = 12,
    MOCHI_PM_FIELD_TARGET = 13,
    MOCHI_PM_FIELD_WRITE = 14,
    MOCHI_PM_FIELD_LEFT = 15,
    MOCHI_PM_FIELD_RIGHT = 16,
    MOCHI_PM_FIELD_PREDICATE = 17,
    MOCHI_PM_FIELD_SUBSEQUENT = 18,
    MOCHI_PM_FIELD_ELSE_CLAUSE = 19,
    MOCHI_PM_FIELD_RESCUE_CLAUSE = 20,
    MOCHI_PM_FIELD_ENSURE_CLAUSE = 21,
    MOCHI_PM_FIELD_REFERENCE = 22,
    MOCHI_PM_FIELD_INDEX = 23,
    MOCHI_PM_FIELD_COLLECTION = 24,
    MOCHI_PM_FIELD_PATTERN = 25,
    MOCHI_PM_FIELD_RESCUE_EXPRESSION = 26,
    MOCHI_PM_FIELD_NEW_NAME = 27,
    MOCHI_PM_FIELD_OLD_NAME = 28,
    MOCHI_PM_FIELD_CALL = 29,
    MOCHI_PM_FIELD_REST = 30,
    MOCHI_PM_FIELD_KEYWORD_REST = 31,
    MOCHI_PM_FIELD_VARIABLE = 32
};

enum mochi_prism_list_kind {
    MOCHI_PM_LIST_NONE = 0,
    MOCHI_PM_LIST_BODY = 1,
    MOCHI_PM_LIST_ARGUMENTS = 2,
    MOCHI_PM_LIST_PARTS = 3,
    MOCHI_PM_LIST_ELEMENTS = 4,
    MOCHI_PM_LIST_LEFTS = 5,
    MOCHI_PM_LIST_RIGHTS = 6,
    MOCHI_PM_LIST_REQUIREDS = 7,
    MOCHI_PM_LIST_OPTIONALS = 8,
    MOCHI_PM_LIST_POSTS = 9,
    MOCHI_PM_LIST_KEYWORDS = 10,
    MOCHI_PM_LIST_LOCALS = 11,
    MOCHI_PM_LIST_CONDITIONS = 12,
    MOCHI_PM_LIST_EXCEPTIONS = 13,
    MOCHI_PM_LIST_NAMES = 14
};

static MOCHI_PM_TLS char *g_name_scratch = NULL;
static MOCHI_PM_TLS size_t g_name_scratch_cap = 0;

static int offset_from_ptr(const mochi_prism_tree_t *tree, const uint8_t *ptr) {
    if (!tree || !ptr || !tree->source) return -1;
    if (ptr < tree->source || ptr > tree->source + tree->source_len) return -1;
    return (int)(ptr - tree->source);
}

static pm_location_t empty_loc(void) {
    pm_location_t loc = {NULL, NULL};
    return loc;
}

void *mochi_prism_parse(const char *source, size_t len) {
    mochi_prism_tree_t *tree = (mochi_prism_tree_t *)calloc(1, sizeof(mochi_prism_tree_t));
    if (!tree) return NULL;

    tree->source_len = len;
    tree->source = (uint8_t *)malloc(len + 1);
    if (!tree->source) {
        free(tree);
        return NULL;
    }
    if (len > 0 && source) {
        memcpy(tree->source, source, len);
    }
    tree->source[len] = '\0';

    pm_parser_init(&tree->parser, tree->source, tree->source_len, &tree->options);
    tree->root = pm_parse(&tree->parser);

    size_t ccount = pm_list_size(&tree->parser.comment_list);
    if (ccount > 0) {
        tree->comments = (pm_comment_t **)calloc(ccount, sizeof(pm_comment_t *));
        if (tree->comments) {
            size_t idx = 0;
            for (pm_list_node_t *cur = tree->parser.comment_list.head;
                 cur != NULL && idx < ccount;
                 cur = cur->next) {
                tree->comments[idx++] = (pm_comment_t *)cur;
            }
            tree->comment_count = (int)idx;
        }
    }

    size_t ecount = pm_list_size(&tree->parser.error_list);
    if (ecount > 0) {
        tree->errors = (pm_diagnostic_t **)calloc(ecount, sizeof(pm_diagnostic_t *));
        if (tree->errors) {
            size_t idx = 0;
            for (pm_list_node_t *cur = tree->parser.error_list.head;
                 cur != NULL && idx < ecount;
                 cur = cur->next) {
                tree->errors[idx++] = (pm_diagnostic_t *)cur;
            }
            tree->error_count = (int)idx;
        }
    }

    return tree;
}

void mochi_prism_tree_free(void *tree_ptr) {
    mochi_prism_tree_t *tree = (mochi_prism_tree_t *)tree_ptr;
    if (!tree) return;
    if (tree->root) {
        pm_node_destroy(&tree->parser, tree->root);
    }
    pm_parser_free(&tree->parser);
    free(tree->comments);
    free(tree->errors);
    free(tree->source);
    free(tree);
}

const void *mochi_prism_root(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    return tree ? tree->root : NULL;
}

size_t mochi_prism_source_size(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    return tree ? tree->source_len : 0;
}

int mochi_prism_error_count(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    return tree ? tree->error_count : 0;
}

int mochi_prism_error_start_offset(const void *tree_ptr, int idx) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || idx < 0 || idx >= tree->error_count) return -1;
    return offset_from_ptr(tree, tree->errors[idx]->location.start);
}

int mochi_prism_error_end_offset(const void *tree_ptr, int idx) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || idx < 0 || idx >= tree->error_count) return -1;
    return offset_from_ptr(tree, tree->errors[idx]->location.end);
}

const char *mochi_prism_error_message(const void *tree_ptr, int idx) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || idx < 0 || idx >= tree->error_count) return "";
    const char *msg = tree->errors[idx]->message;
    return msg ? msg : "";
}

int mochi_prism_comment_count(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    return tree ? tree->comment_count : 0;
}

int mochi_prism_comment_start_offset(const void *tree_ptr, int idx) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || idx < 0 || idx >= tree->comment_count) return -1;
    return offset_from_ptr(tree, tree->comments[idx]->location.start);
}

int mochi_prism_comment_end_offset(const void *tree_ptr, int idx) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || idx < 0 || idx >= tree->comment_count) return -1;
    return offset_from_ptr(tree, tree->comments[idx]->location.end);
}

int mochi_prism_node_type_id(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    return node ? (int)node->type : 0;
}

const char *mochi_prism_node_type_name(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node) return "";
    const char *name = pm_node_type_to_str(node->type);
    return name ? name : "";
}

int mochi_prism_node_start_offset(const void *tree_ptr, const void *node_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!tree || !node) return -1;
    return offset_from_ptr(tree, node->location.start);
}

int mochi_prism_node_end_offset(const void *tree_ptr, const void *node_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!tree || !node) return -1;
    return offset_from_ptr(tree, node->location.end);
}

int mochi_prism_node_flags(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    return node ? (int)node->flags : 0;
}

int mochi_prism_node_is_missing(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    return (node && PM_NODE_TYPE_P(node, PM_MISSING_NODE)) ? 1 : 0;
}

typedef struct mochi_child_iter_ctx {
    int count;
    int target_index;
    const pm_node_t *found;
} mochi_child_iter_ctx_t;

static bool count_child_cb(const pm_node_t *child, void *data) {
    (void)child;
    mochi_child_iter_ctx_t *ctx = (mochi_child_iter_ctx_t *)data;
    ctx->count++;
    return false;
}

static bool find_child_cb(const pm_node_t *child, void *data) {
    mochi_child_iter_ctx_t *ctx = (mochi_child_iter_ctx_t *)data;
    if (ctx->count == ctx->target_index) {
        ctx->found = child;
    }
    ctx->count++;
    return false;
}

int mochi_prism_node_child_count(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node) return 0;
    mochi_child_iter_ctx_t ctx = {0, -1, NULL};
    pm_visit_child_nodes(node, count_child_cb, &ctx);
    return ctx.count;
}

const void *mochi_prism_node_child_at(const void *node_ptr, int index) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node || index < 0) return NULL;
    mochi_child_iter_ctx_t ctx = {0, index, NULL};
    pm_visit_child_nodes(node, find_child_cb, &ctx);
    return ctx.found;
}

int mochi_prism_call_is_attribute_write(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node || !PM_NODE_TYPE_P(node, PM_CALL_NODE)) return 0;
    return PM_NODE_FLAG_P(node, PM_CALL_NODE_FLAGS_ATTRIBUTE_WRITE) ? 1 : 0;
}

int mochi_prism_call_is_variable_call(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node || !PM_NODE_TYPE_P(node, PM_CALL_NODE)) return 0;
    return PM_NODE_FLAG_P(node, PM_CALL_NODE_FLAGS_VARIABLE_CALL) ? 1 : 0;
}

int mochi_prism_call_is_safe_navigation(const void *node_ptr) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node || !PM_NODE_TYPE_P(node, PM_CALL_NODE)) return 0;
    return PM_NODE_FLAG_P(node, PM_CALL_NODE_FLAGS_SAFE_NAVIGATION) ? 1 : 0;
}

const char *mochi_prism_node_name(const void *tree_ptr, const void *node_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!tree || !node) return "";

    pm_constant_id_t cid = PM_CONSTANT_ID_UNSET;
    switch (PM_NODE_TYPE(node)) {
        case PM_CALL_NODE:
            cid = ((const pm_call_node_t *)node)->name;
            break;
        case PM_DEF_NODE:
            cid = ((const pm_def_node_t *)node)->name;
            break;
        case PM_CLASS_NODE:
            cid = ((const pm_class_node_t *)node)->name;
            break;
        case PM_MODULE_NODE:
            cid = ((const pm_module_node_t *)node)->name;
            break;
        case PM_CONSTANT_READ_NODE:
            cid = ((const pm_constant_read_node_t *)node)->name;
            break;
        case PM_CONSTANT_TARGET_NODE:
            cid = ((const pm_constant_target_node_t *)node)->name;
            break;
        case PM_CONSTANT_PATH_NODE:
            cid = ((const pm_constant_path_node_t *)node)->name;
            break;
        case PM_CONSTANT_PATH_TARGET_NODE:
            cid = ((const pm_constant_path_target_node_t *)node)->name;
            break;
        case PM_CALL_TARGET_NODE:
            cid = ((const pm_call_target_node_t *)node)->name;
            break;
        case PM_REQUIRED_PARAMETER_NODE:
            cid = ((const pm_required_parameter_node_t *)node)->name;
            break;
        case PM_OPTIONAL_PARAMETER_NODE:
            cid = ((const pm_optional_parameter_node_t *)node)->name;
            break;
        case PM_REST_PARAMETER_NODE:
            cid = ((const pm_rest_parameter_node_t *)node)->name;
            break;
        case PM_REQUIRED_KEYWORD_PARAMETER_NODE:
            cid = ((const pm_required_keyword_parameter_node_t *)node)->name;
            break;
        case PM_OPTIONAL_KEYWORD_PARAMETER_NODE:
            cid = ((const pm_optional_keyword_parameter_node_t *)node)->name;
            break;
        case PM_KEYWORD_REST_PARAMETER_NODE:
            cid = ((const pm_keyword_rest_parameter_node_t *)node)->name;
            break;
        case PM_BLOCK_PARAMETER_NODE:
            cid = ((const pm_block_parameter_node_t *)node)->name;
            break;
        case PM_LOCAL_VARIABLE_READ_NODE:
            cid = ((const pm_local_variable_read_node_t *)node)->name;
            break;
        case PM_LOCAL_VARIABLE_TARGET_NODE:
            cid = ((const pm_local_variable_target_node_t *)node)->name;
            break;
        case PM_LOCAL_VARIABLE_WRITE_NODE:
            cid = ((const pm_local_variable_write_node_t *)node)->name;
            break;
        case PM_INSTANCE_VARIABLE_WRITE_NODE:
            cid = ((const pm_instance_variable_write_node_t *)node)->name;
            break;
        case PM_CLASS_VARIABLE_WRITE_NODE:
            cid = ((const pm_class_variable_write_node_t *)node)->name;
            break;
        case PM_GLOBAL_VARIABLE_WRITE_NODE:
            cid = ((const pm_global_variable_write_node_t *)node)->name;
            break;
        case PM_CONSTANT_WRITE_NODE:
            cid = ((const pm_constant_write_node_t *)node)->name;
            break;
        default:
            return "";
    }

    if (cid == PM_CONSTANT_ID_UNSET) return "";
    const pm_constant_t *c = pm_constant_pool_id_to_constant(&tree->parser.constant_pool, cid);
    if (!c || !c->start) return "";

    if (c->length + 1 > g_name_scratch_cap) {
        size_t new_cap = c->length + 1;
        if (new_cap < 64) new_cap = 64;
        char *next = (char *)realloc(g_name_scratch, new_cap);
        if (!next) return "";
        g_name_scratch = next;
        g_name_scratch_cap = new_cap;
    }
    if (c->length > 0) {
        memcpy(g_name_scratch, c->start, c->length);
    }
    g_name_scratch[c->length] = '\0';
    return g_name_scratch;
}

static pm_location_t extract_node_loc(const pm_node_t *node, int loc_kind) {
    if (!node) return empty_loc();

    switch (PM_NODE_TYPE(node)) {
        case PM_CALL_NODE: {
            const pm_call_node_t *n = (const pm_call_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_CALL_OPERATOR) return n->call_operator_loc;
            if (loc_kind == MOCHI_PM_LOC_MESSAGE) return n->message_loc;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            if (loc_kind == MOCHI_PM_LOC_EQUAL) return n->equal_loc;
            break;
        }
        case PM_CALL_TARGET_NODE: {
            const pm_call_target_node_t *n = (const pm_call_target_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_CALL_OPERATOR) return n->call_operator_loc;
            if (loc_kind == MOCHI_PM_LOC_MESSAGE) return n->message_loc;
            break;
        }
        case PM_INDEX_TARGET_NODE: {
            const pm_index_target_node_t *n = (const pm_index_target_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_CLASS_NODE: {
            const pm_class_node_t *n = (const pm_class_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_INHERITANCE_OPERATOR) return n->inheritance_operator_loc;
            if (loc_kind == MOCHI_PM_LOC_END_KEYWORD) return n->end_keyword_loc;
            break;
        }
        case PM_MODULE_NODE: {
            const pm_module_node_t *n = (const pm_module_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_END_KEYWORD) return n->end_keyword_loc;
            break;
        }
        case PM_DEF_NODE: {
            const pm_def_node_t *n = (const pm_def_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_LPAREN) return n->lparen_loc;
            if (loc_kind == MOCHI_PM_LOC_RPAREN) return n->rparen_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            if (loc_kind == MOCHI_PM_LOC_EQUAL) return n->equal_loc;
            if (loc_kind == MOCHI_PM_LOC_END_KEYWORD) return n->end_keyword_loc;
            break;
        }
        case PM_BLOCK_NODE: {
            const pm_block_node_t *n = (const pm_block_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_BLOCK_PARAMETERS_NODE: {
            const pm_block_parameters_node_t *n = (const pm_block_parameters_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_LAMBDA_NODE: {
            const pm_lambda_node_t *n = (const pm_lambda_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_SUPER_NODE: {
            const pm_super_node_t *n = (const pm_super_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_KEYWORD) return n->keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_LPAREN) return n->lparen_loc;
            if (loc_kind == MOCHI_PM_LOC_RPAREN) return n->rparen_loc;
            break;
        }
        case PM_STRING_NODE: {
            const pm_string_node_t *n = (const pm_string_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CONTENT) return n->content_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_INTERPOLATED_STRING_NODE: {
            const pm_interpolated_string_node_t *n = (const pm_interpolated_string_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_X_STRING_NODE: {
            const pm_x_string_node_t *n = (const pm_x_string_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CONTENT) return n->content_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_INTERPOLATED_X_STRING_NODE: {
            const pm_interpolated_x_string_node_t *n = (const pm_interpolated_x_string_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_REGULAR_EXPRESSION_NODE: {
            const pm_regular_expression_node_t *n = (const pm_regular_expression_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CONTENT) return n->content_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_INTERPOLATED_REGULAR_EXPRESSION_NODE: {
            const pm_interpolated_regular_expression_node_t *n = (const pm_interpolated_regular_expression_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_SYMBOL_NODE: {
            const pm_symbol_node_t *n = (const pm_symbol_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_VALUE) return n->value_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_INTERPOLATED_SYMBOL_NODE: {
            const pm_interpolated_symbol_node_t *n = (const pm_interpolated_symbol_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_ARRAY_NODE: {
            const pm_array_node_t *n = (const pm_array_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_ASSOC_NODE: {
            const pm_assoc_node_t *n = (const pm_assoc_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_CONSTANT_PATH_NODE: {
            const pm_constant_path_node_t *n = (const pm_constant_path_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            break;
        }
        case PM_CONSTANT_PATH_TARGET_NODE: {
            const pm_constant_path_target_node_t *n = (const pm_constant_path_target_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            break;
        }
        case PM_OPTIONAL_PARAMETER_NODE: {
            const pm_optional_parameter_node_t *n = (const pm_optional_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_OPTIONAL_KEYWORD_PARAMETER_NODE: {
            const pm_optional_keyword_parameter_node_t *n = (const pm_optional_keyword_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            break;
        }
        case PM_REST_PARAMETER_NODE: {
            const pm_rest_parameter_node_t *n = (const pm_rest_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_REQUIRED_KEYWORD_PARAMETER_NODE: {
            const pm_required_keyword_parameter_node_t *n = (const pm_required_keyword_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            break;
        }
        case PM_KEYWORD_REST_PARAMETER_NODE: {
            const pm_keyword_rest_parameter_node_t *n = (const pm_keyword_rest_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_BLOCK_PARAMETER_NODE: {
            const pm_block_parameter_node_t *n = (const pm_block_parameter_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_LOCAL_VARIABLE_WRITE_NODE: {
            const pm_local_variable_write_node_t *n = (const pm_local_variable_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_INSTANCE_VARIABLE_WRITE_NODE: {
            const pm_instance_variable_write_node_t *n = (const pm_instance_variable_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_CLASS_VARIABLE_WRITE_NODE: {
            const pm_class_variable_write_node_t *n = (const pm_class_variable_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_GLOBAL_VARIABLE_WRITE_NODE: {
            const pm_global_variable_write_node_t *n = (const pm_global_variable_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_CONSTANT_WRITE_NODE: {
            const pm_constant_write_node_t *n = (const pm_constant_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_NAME) return n->name_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_LOCAL_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_LOCAL_VARIABLE_AND_WRITE_NODE:
        case PM_LOCAL_VARIABLE_OR_WRITE_NODE: {
            if (loc_kind == MOCHI_PM_LOC_NAME) {
                return ((const pm_local_variable_operator_write_node_t *)node)->name_loc;
            }
            break;
        }
        case PM_INSTANCE_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_AND_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_OR_WRITE_NODE: {
            if (loc_kind == MOCHI_PM_LOC_NAME) {
                return ((const pm_instance_variable_operator_write_node_t *)node)->name_loc;
            }
            break;
        }
        case PM_CLASS_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_CLASS_VARIABLE_AND_WRITE_NODE:
        case PM_CLASS_VARIABLE_OR_WRITE_NODE: {
            if (loc_kind == MOCHI_PM_LOC_NAME) {
                return ((const pm_class_variable_operator_write_node_t *)node)->name_loc;
            }
            break;
        }
        case PM_GLOBAL_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_AND_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_OR_WRITE_NODE: {
            if (loc_kind == MOCHI_PM_LOC_NAME) {
                return ((const pm_global_variable_operator_write_node_t *)node)->name_loc;
            }
            break;
        }
        case PM_CONSTANT_OPERATOR_WRITE_NODE:
        case PM_CONSTANT_AND_WRITE_NODE:
        case PM_CONSTANT_OR_WRITE_NODE: {
            if (loc_kind == MOCHI_PM_LOC_NAME) {
                return ((const pm_constant_operator_write_node_t *)node)->name_loc;
            }
            break;
        }
        case PM_CALL_OPERATOR_WRITE_NODE: {
            const pm_call_operator_write_node_t *n = (const pm_call_operator_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_MESSAGE) return n->message_loc;
            if (loc_kind == MOCHI_PM_LOC_CALL_OPERATOR) return n->call_operator_loc;
            break;
        }
        case PM_CALL_AND_WRITE_NODE: {
            const pm_call_and_write_node_t *n = (const pm_call_and_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_MESSAGE) return n->message_loc;
            if (loc_kind == MOCHI_PM_LOC_CALL_OPERATOR) return n->call_operator_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_CALL_OR_WRITE_NODE: {
            const pm_call_or_write_node_t *n = (const pm_call_or_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_MESSAGE) return n->message_loc;
            if (loc_kind == MOCHI_PM_LOC_CALL_OPERATOR) return n->call_operator_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_INDEX_OPERATOR_WRITE_NODE: {
            const pm_index_operator_write_node_t *n = (const pm_index_operator_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_INDEX_AND_WRITE_NODE: {
            const pm_index_and_write_node_t *n = (const pm_index_and_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_INDEX_OR_WRITE_NODE: {
            const pm_index_or_write_node_t *n = (const pm_index_or_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_OPENING) return n->opening_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_MULTI_WRITE_NODE: {
            const pm_multi_write_node_t *n = (const pm_multi_write_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_LPAREN) return n->lparen_loc;
            if (loc_kind == MOCHI_PM_LOC_RPAREN) return n->rparen_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        case PM_MULTI_TARGET_NODE: {
            const pm_multi_target_node_t *n = (const pm_multi_target_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_LPAREN) return n->lparen_loc;
            if (loc_kind == MOCHI_PM_LOC_RPAREN) return n->rparen_loc;
            break;
        }
        case PM_AND_NODE:
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return ((const pm_and_node_t *)node)->operator_loc;
            break;
        case PM_OR_NODE:
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return ((const pm_or_node_t *)node)->operator_loc;
            break;
        case PM_IF_NODE: {
            const pm_if_node_t *n = (const pm_if_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_IF_KEYWORD) return n->if_keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_END_KEYWORD) return n->end_keyword_loc;
            break;
        }
        case PM_UNLESS_NODE: {
            const pm_unless_node_t *n = (const pm_unless_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_KEYWORD) return n->keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_END_KEYWORD) return n->end_keyword_loc;
            break;
        }
        case PM_WHILE_NODE: {
            const pm_while_node_t *n = (const pm_while_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_KEYWORD) return n->keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_UNTIL_NODE: {
            const pm_until_node_t *n = (const pm_until_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_KEYWORD) return n->keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_CLOSING) return n->closing_loc;
            break;
        }
        case PM_RESCUE_NODE: {
            const pm_rescue_node_t *n = (const pm_rescue_node_t *)node;
            if (loc_kind == MOCHI_PM_LOC_KEYWORD) return n->keyword_loc;
            if (loc_kind == MOCHI_PM_LOC_OPERATOR) return n->operator_loc;
            break;
        }
        default:
            break;
    }
    return empty_loc();
}

int mochi_prism_loc_present(const void *node_ptr, int loc_kind) {
    pm_location_t loc = extract_node_loc((const pm_node_t *)node_ptr, loc_kind);
    return loc.start != NULL ? 1 : 0;
}

int mochi_prism_loc_start(const void *tree_ptr, const void *node_ptr, int loc_kind) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_location_t loc = extract_node_loc((const pm_node_t *)node_ptr, loc_kind);
    return loc.start ? offset_from_ptr(tree, loc.start) : -1;
}

int mochi_prism_loc_end(const void *tree_ptr, const void *node_ptr, int loc_kind) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_location_t loc = extract_node_loc((const pm_node_t *)node_ptr, loc_kind);
    return loc.end ? offset_from_ptr(tree, loc.end) : -1;
}

const void *mochi_prism_node_field(const void *node_ptr, int field_kind) {
    const pm_node_t *node = (const pm_node_t *)node_ptr;
    if (!node) return NULL;

    switch (PM_NODE_TYPE(node)) {
        case PM_PROGRAM_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_program_node_t *)node)->statements;
            break;
        case PM_CLASS_NODE: {
            const pm_class_node_t *n = (const pm_class_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_CONSTANT_PATH) return n->constant_path;
            if (field_kind == MOCHI_PM_FIELD_SUPERCLASS) return n->superclass;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_MODULE_NODE: {
            const pm_module_node_t *n = (const pm_module_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_CONSTANT_PATH) return n->constant_path;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_SINGLETON_CLASS_NODE: {
            const pm_singleton_class_node_t *n = (const pm_singleton_class_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_EXPRESSION) return n->expression;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_DEF_NODE: {
            const pm_def_node_t *n = (const pm_def_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_PARAMETERS) return n->parameters;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_PARAMETERS_NODE: {
            const pm_parameters_node_t *n = (const pm_parameters_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_REST) return n->rest;
            if (field_kind == MOCHI_PM_FIELD_KEYWORD_REST) return n->keyword_rest;
            if (field_kind == MOCHI_PM_FIELD_BLOCK) return n->block;
            break;
        }
        case PM_BLOCK_PARAMETERS_NODE:
            if (field_kind == MOCHI_PM_FIELD_PARAMETERS) return ((const pm_block_parameters_node_t *)node)->parameters;
            break;
        case PM_CALL_NODE: {
            const pm_call_node_t *n = (const pm_call_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            if (field_kind == MOCHI_PM_FIELD_BLOCK) return n->block;
            break;
        }
        case PM_BLOCK_NODE: {
            const pm_block_node_t *n = (const pm_block_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PARAMETERS) return n->parameters;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_BLOCK_ARGUMENT_NODE:
            if (field_kind == MOCHI_PM_FIELD_EXPRESSION) return ((const pm_block_argument_node_t *)node)->expression;
            break;
        case PM_LAMBDA_NODE: {
            const pm_lambda_node_t *n = (const pm_lambda_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PARAMETERS) return n->parameters;
            if (field_kind == MOCHI_PM_FIELD_BODY) return n->body;
            break;
        }
        case PM_SUPER_NODE: {
            const pm_super_node_t *n = (const pm_super_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            if (field_kind == MOCHI_PM_FIELD_BLOCK) return n->block;
            break;
        }
        case PM_FORWARDING_SUPER_NODE:
            if (field_kind == MOCHI_PM_FIELD_BLOCK) return ((const pm_forwarding_super_node_t *)node)->block;
            break;
        case PM_YIELD_NODE:
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return ((const pm_yield_node_t *)node)->arguments;
            break;
        case PM_RETURN_NODE:
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return ((const pm_return_node_t *)node)->arguments;
            break;
        case PM_BREAK_NODE:
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return ((const pm_break_node_t *)node)->arguments;
            break;
        case PM_NEXT_NODE:
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return ((const pm_next_node_t *)node)->arguments;
            break;
        case PM_EMBEDDED_STATEMENTS_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_embedded_statements_node_t *)node)->statements;
            break;
        case PM_EMBEDDED_VARIABLE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VARIABLE) return ((const pm_embedded_variable_node_t *)node)->variable;
            break;
        case PM_ASSOC_NODE: {
            const pm_assoc_node_t *n = (const pm_assoc_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_KEY) return n->key;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_ASSOC_SPLAT_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_assoc_splat_node_t *)node)->value;
            break;
        case PM_SPLAT_NODE:
            if (field_kind == MOCHI_PM_FIELD_EXPRESSION) return ((const pm_splat_node_t *)node)->expression;
            break;
        case PM_PARENTHESES_NODE:
            if (field_kind == MOCHI_PM_FIELD_BODY) return ((const pm_parentheses_node_t *)node)->body;
            break;
        case PM_CONSTANT_PATH_NODE:
            if (field_kind == MOCHI_PM_FIELD_PARENT) return ((const pm_constant_path_node_t *)node)->parent;
            break;
        case PM_CONSTANT_PATH_TARGET_NODE:
            if (field_kind == MOCHI_PM_FIELD_PARENT) return ((const pm_constant_path_target_node_t *)node)->parent;
            break;
        case PM_OPTIONAL_PARAMETER_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_optional_parameter_node_t *)node)->value;
            break;
        case PM_OPTIONAL_KEYWORD_PARAMETER_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_optional_keyword_parameter_node_t *)node)->value;
            break;
        case PM_LOCAL_VARIABLE_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_local_variable_write_node_t *)node)->value;
            break;
        case PM_INSTANCE_VARIABLE_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_instance_variable_write_node_t *)node)->value;
            break;
        case PM_CLASS_VARIABLE_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_class_variable_write_node_t *)node)->value;
            break;
        case PM_GLOBAL_VARIABLE_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_global_variable_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_constant_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_PATH_WRITE_NODE: {
            const pm_constant_path_write_node_t *n = (const pm_constant_path_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_TARGET) return n->target;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_SHAREABLE_CONSTANT_NODE:
            if (field_kind == MOCHI_PM_FIELD_WRITE) return ((const pm_shareable_constant_node_t *)node)->write;
            break;
        case PM_MULTI_WRITE_NODE: {
            const pm_multi_write_node_t *n = (const pm_multi_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_REST) return n->rest;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_MULTI_TARGET_NODE:
            if (field_kind == MOCHI_PM_FIELD_REST) return ((const pm_multi_target_node_t *)node)->rest;
            break;
        case PM_CALL_TARGET_NODE:
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return ((const pm_call_target_node_t *)node)->receiver;
            break;
        case PM_INDEX_TARGET_NODE: {
            const pm_index_target_node_t *n = (const pm_index_target_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            break;
        }
        case PM_LOCAL_VARIABLE_OPERATOR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_local_variable_operator_write_node_t *)node)->value;
            break;
        case PM_LOCAL_VARIABLE_AND_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_local_variable_and_write_node_t *)node)->value;
            break;
        case PM_LOCAL_VARIABLE_OR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_local_variable_or_write_node_t *)node)->value;
            break;
        case PM_INSTANCE_VARIABLE_OPERATOR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_instance_variable_operator_write_node_t *)node)->value;
            break;
        case PM_INSTANCE_VARIABLE_AND_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_instance_variable_and_write_node_t *)node)->value;
            break;
        case PM_INSTANCE_VARIABLE_OR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_instance_variable_or_write_node_t *)node)->value;
            break;
        case PM_CLASS_VARIABLE_OPERATOR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_class_variable_operator_write_node_t *)node)->value;
            break;
        case PM_CLASS_VARIABLE_AND_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_class_variable_and_write_node_t *)node)->value;
            break;
        case PM_CLASS_VARIABLE_OR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_class_variable_or_write_node_t *)node)->value;
            break;
        case PM_GLOBAL_VARIABLE_OPERATOR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_global_variable_operator_write_node_t *)node)->value;
            break;
        case PM_GLOBAL_VARIABLE_AND_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_global_variable_and_write_node_t *)node)->value;
            break;
        case PM_GLOBAL_VARIABLE_OR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_global_variable_or_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_OPERATOR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_constant_operator_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_AND_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_constant_and_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_OR_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_constant_or_write_node_t *)node)->value;
            break;
        case PM_CONSTANT_PATH_OPERATOR_WRITE_NODE: {
            const pm_constant_path_operator_write_node_t *n = (const pm_constant_path_operator_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_TARGET) return n->target;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_CONSTANT_PATH_AND_WRITE_NODE: {
            const pm_constant_path_and_write_node_t *n = (const pm_constant_path_and_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_TARGET) return n->target;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_CONSTANT_PATH_OR_WRITE_NODE: {
            const pm_constant_path_or_write_node_t *n = (const pm_constant_path_or_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_TARGET) return n->target;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_CALL_OPERATOR_WRITE_NODE: {
            const pm_call_operator_write_node_t *n = (const pm_call_operator_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_CALL_AND_WRITE_NODE: {
            const pm_call_and_write_node_t *n = (const pm_call_and_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_CALL_OR_WRITE_NODE: {
            const pm_call_or_write_node_t *n = (const pm_call_or_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_INDEX_OPERATOR_WRITE_NODE: {
            const pm_index_operator_write_node_t *n = (const pm_index_operator_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_INDEX_AND_WRITE_NODE: {
            const pm_index_and_write_node_t *n = (const pm_index_and_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_INDEX_OR_WRITE_NODE: {
            const pm_index_or_write_node_t *n = (const pm_index_or_write_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_RECEIVER) return n->receiver;
            if (field_kind == MOCHI_PM_FIELD_ARGUMENTS) return n->arguments;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            break;
        }
        case PM_AND_NODE: {
            const pm_and_node_t *n = (const pm_and_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_LEFT) return n->left;
            if (field_kind == MOCHI_PM_FIELD_RIGHT) return n->right;
            break;
        }
        case PM_OR_NODE: {
            const pm_or_node_t *n = (const pm_or_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_LEFT) return n->left;
            if (field_kind == MOCHI_PM_FIELD_RIGHT) return n->right;
            break;
        }
        case PM_IF_NODE: {
            const pm_if_node_t *n = (const pm_if_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            if (field_kind == MOCHI_PM_FIELD_SUBSEQUENT) return n->subsequent;
            break;
        }
        case PM_UNLESS_NODE: {
            const pm_unless_node_t *n = (const pm_unless_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            if (field_kind == MOCHI_PM_FIELD_ELSE_CLAUSE) return n->else_clause;
            break;
        }
        case PM_ELSE_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_else_node_t *)node)->statements;
            break;
        case PM_WHILE_NODE: {
            const pm_while_node_t *n = (const pm_while_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            break;
        }
        case PM_UNTIL_NODE: {
            const pm_until_node_t *n = (const pm_until_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            break;
        }
        case PM_CASE_NODE: {
            const pm_case_node_t *n = (const pm_case_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_ELSE_CLAUSE) return n->else_clause;
            break;
        }
        case PM_CASE_MATCH_NODE: {
            const pm_case_match_node_t *n = (const pm_case_match_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PREDICATE) return n->predicate;
            if (field_kind == MOCHI_PM_FIELD_ELSE_CLAUSE) return n->else_clause;
            break;
        }
        case PM_WHEN_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_when_node_t *)node)->statements;
            break;
        case PM_IN_NODE: {
            const pm_in_node_t *n = (const pm_in_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_PATTERN) return n->pattern;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            break;
        }
        case PM_FOR_NODE: {
            const pm_for_node_t *n = (const pm_for_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_INDEX) return n->index;
            if (field_kind == MOCHI_PM_FIELD_COLLECTION) return n->collection;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            break;
        }
        case PM_BEGIN_NODE: {
            const pm_begin_node_t *n = (const pm_begin_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            if (field_kind == MOCHI_PM_FIELD_RESCUE_CLAUSE) return n->rescue_clause;
            if (field_kind == MOCHI_PM_FIELD_ELSE_CLAUSE) return n->else_clause;
            if (field_kind == MOCHI_PM_FIELD_ENSURE_CLAUSE) return n->ensure_clause;
            break;
        }
        case PM_RESCUE_NODE: {
            const pm_rescue_node_t *n = (const pm_rescue_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_REFERENCE) return n->reference;
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return n->statements;
            if (field_kind == MOCHI_PM_FIELD_SUBSEQUENT) return n->subsequent;
            break;
        }
        case PM_RESCUE_MODIFIER_NODE: {
            const pm_rescue_modifier_node_t *n = (const pm_rescue_modifier_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_EXPRESSION) return n->expression;
            if (field_kind == MOCHI_PM_FIELD_RESCUE_EXPRESSION) return n->rescue_expression;
            break;
        }
        case PM_ENSURE_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_ensure_node_t *)node)->statements;
            break;
        case PM_DEFINED_NODE:
            if (field_kind == MOCHI_PM_FIELD_VALUE) return ((const pm_defined_node_t *)node)->value;
            break;
        case PM_RANGE_NODE: {
            const pm_range_node_t *n = (const pm_range_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_LEFT) return n->left;
            if (field_kind == MOCHI_PM_FIELD_RIGHT) return n->right;
            break;
        }
        case PM_FLIP_FLOP_NODE: {
            const pm_flip_flop_node_t *n = (const pm_flip_flop_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_LEFT) return n->left;
            if (field_kind == MOCHI_PM_FIELD_RIGHT) return n->right;
            break;
        }
        case PM_ALIAS_METHOD_NODE: {
            const pm_alias_method_node_t *n = (const pm_alias_method_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_NEW_NAME) return n->new_name;
            if (field_kind == MOCHI_PM_FIELD_OLD_NAME) return n->old_name;
            break;
        }
        case PM_ALIAS_GLOBAL_VARIABLE_NODE: {
            const pm_alias_global_variable_node_t *n = (const pm_alias_global_variable_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_NEW_NAME) return n->new_name;
            if (field_kind == MOCHI_PM_FIELD_OLD_NAME) return n->old_name;
            break;
        }
        case PM_MATCH_WRITE_NODE:
            if (field_kind == MOCHI_PM_FIELD_CALL) return ((const pm_match_write_node_t *)node)->call;
            break;
        case PM_MATCH_PREDICATE_NODE: {
            const pm_match_predicate_node_t *n = (const pm_match_predicate_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            if (field_kind == MOCHI_PM_FIELD_PATTERN) return n->pattern;
            break;
        }
        case PM_MATCH_REQUIRED_NODE: {
            const pm_match_required_node_t *n = (const pm_match_required_node_t *)node;
            if (field_kind == MOCHI_PM_FIELD_VALUE) return n->value;
            if (field_kind == MOCHI_PM_FIELD_PATTERN) return n->pattern;
            break;
        }
        case PM_PRE_EXECUTION_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_pre_execution_node_t *)node)->statements;
            break;
        case PM_POST_EXECUTION_NODE:
            if (field_kind == MOCHI_PM_FIELD_STATEMENTS) return ((const pm_post_execution_node_t *)node)->statements;
            break;
        default:
            break;
    }
    return NULL;
}

static const pm_node_list_t *extract_node_list(const pm_node_t *node, int list_kind) {
    if (!node) return NULL;

    switch (PM_NODE_TYPE(node)) {
        case PM_STATEMENTS_NODE:
            if (list_kind == MOCHI_PM_LIST_BODY) return &((const pm_statements_node_t *)node)->body;
            break;
        case PM_ARGUMENTS_NODE:
            if (list_kind == MOCHI_PM_LIST_ARGUMENTS) return &((const pm_arguments_node_t *)node)->arguments;
            break;
        case PM_ARRAY_NODE:
            if (list_kind == MOCHI_PM_LIST_ELEMENTS) return &((const pm_array_node_t *)node)->elements;
            break;
        case PM_HASH_NODE:
            if (list_kind == MOCHI_PM_LIST_ELEMENTS) return &((const pm_hash_node_t *)node)->elements;
            break;
        case PM_KEYWORD_HASH_NODE:
            if (list_kind == MOCHI_PM_LIST_ELEMENTS) return &((const pm_keyword_hash_node_t *)node)->elements;
            break;
        case PM_INTERPOLATED_STRING_NODE:
            if (list_kind == MOCHI_PM_LIST_PARTS) return &((const pm_interpolated_string_node_t *)node)->parts;
            break;
        case PM_INTERPOLATED_X_STRING_NODE:
            if (list_kind == MOCHI_PM_LIST_PARTS) return &((const pm_interpolated_x_string_node_t *)node)->parts;
            break;
        case PM_INTERPOLATED_REGULAR_EXPRESSION_NODE:
            if (list_kind == MOCHI_PM_LIST_PARTS) return &((const pm_interpolated_regular_expression_node_t *)node)->parts;
            break;
        case PM_INTERPOLATED_SYMBOL_NODE:
            if (list_kind == MOCHI_PM_LIST_PARTS) return &((const pm_interpolated_symbol_node_t *)node)->parts;
            break;
        case PM_PARAMETERS_NODE: {
            const pm_parameters_node_t *n = (const pm_parameters_node_t *)node;
            if (list_kind == MOCHI_PM_LIST_REQUIREDS) return &n->requireds;
            if (list_kind == MOCHI_PM_LIST_OPTIONALS) return &n->optionals;
            if (list_kind == MOCHI_PM_LIST_POSTS) return &n->posts;
            if (list_kind == MOCHI_PM_LIST_KEYWORDS) return &n->keywords;
            break;
        }
        case PM_BLOCK_PARAMETERS_NODE:
            if (list_kind == MOCHI_PM_LIST_LOCALS) return &((const pm_block_parameters_node_t *)node)->locals;
            break;
        case PM_MULTI_WRITE_NODE: {
            const pm_multi_write_node_t *n = (const pm_multi_write_node_t *)node;
            if (list_kind == MOCHI_PM_LIST_LEFTS) return &n->lefts;
            if (list_kind == MOCHI_PM_LIST_RIGHTS) return &n->rights;
            break;
        }
        case PM_MULTI_TARGET_NODE: {
            const pm_multi_target_node_t *n = (const pm_multi_target_node_t *)node;
            if (list_kind == MOCHI_PM_LIST_LEFTS) return &n->lefts;
            if (list_kind == MOCHI_PM_LIST_RIGHTS) return &n->rights;
            break;
        }
        case PM_CASE_NODE:
            if (list_kind == MOCHI_PM_LIST_CONDITIONS) return &((const pm_case_node_t *)node)->conditions;
            break;
        case PM_CASE_MATCH_NODE:
            if (list_kind == MOCHI_PM_LIST_CONDITIONS) return &((const pm_case_match_node_t *)node)->conditions;
            break;
        case PM_WHEN_NODE:
            if (list_kind == MOCHI_PM_LIST_CONDITIONS) return &((const pm_when_node_t *)node)->conditions;
            break;
        case PM_RESCUE_NODE:
            if (list_kind == MOCHI_PM_LIST_EXCEPTIONS) return &((const pm_rescue_node_t *)node)->exceptions;
            break;
        case PM_UNDEF_NODE:
            if (list_kind == MOCHI_PM_LIST_NAMES) return &((const pm_undef_node_t *)node)->names;
            break;
        default:
            break;
    }
    return NULL;
}

int mochi_prism_node_list_len(const void *node_ptr, int list_kind) {
    const pm_node_list_t *list = extract_node_list((const pm_node_t *)node_ptr, list_kind);
    return list ? (int)list->size : 0;
}

const void *mochi_prism_node_list_at(const void *node_ptr, int list_kind, int index) {
    const pm_node_list_t *list = extract_node_list((const pm_node_t *)node_ptr, list_kind);
    if (!list || index < 0 || (size_t)index >= list->size) return NULL;
    return list->nodes[index];
}
