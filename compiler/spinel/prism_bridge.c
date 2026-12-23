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

/* ============================================================================
 * Fast direct libprism C walkers (zero Ruby AST wrapper allocations)
 * ============================================================================ */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} mochi_pm_buf_t;

static void pm_buf_reserve(mochi_pm_buf_t *b, size_t extra) {
    if (b->len + extra + 1 <= b->cap) return;
    size_t new_cap = b->cap ? b->cap * 2 : 256;
    while (new_cap < b->len + extra + 1) new_cap *= 2;
    char *next = (char *)realloc(b->data, new_cap);
    if (!next) return;
    b->data = next;
    b->cap = new_cap;
}

static void pm_buf_append_len(mochi_pm_buf_t *b, const char *s, size_t n) {
    if (n == 0) return;
    pm_buf_reserve(b, n);
    if (!b->data || b->len + n + 1 > b->cap) return;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static void pm_buf_append(mochi_pm_buf_t *b, const char *s) {
    if (s) pm_buf_append_len(b, s, strlen(s));
}

static void pm_buf_append_char(mochi_pm_buf_t *b, char c) {
    pm_buf_reserve(b, 1);
    if (!b->data || b->len + 2 > b->cap) return;
    b->data[b->len++] = c;
    b->data[b->len] = '\0';
}

static void pm_buf_append_int(mochi_pm_buf_t *b, int v) {
    char tmp[32];
    int n = snprintf(tmp, sizeof(tmp), "%d", v);
    if (n > 0) pm_buf_append_len(b, tmp, (size_t)n);
}

static MOCHI_PM_TLS mochi_pm_buf_t g_pm_out = {NULL, 0, 0};

static void pm_out_reset(void) {
    if (!g_pm_out.data) {
        g_pm_out.cap = 512;
        g_pm_out.data = (char *)malloc(g_pm_out.cap);
    }
    if (g_pm_out.data) {
        g_pm_out.data[0] = '\0';
    }
    g_pm_out.len = 0;
}

static const pm_constant_t *pm_lookup_const(const mochi_prism_tree_t *tree, pm_constant_id_t cid) {
    if (cid == PM_CONSTANT_ID_UNSET) return NULL;
    return pm_constant_pool_id_to_constant(&tree->parser.constant_pool, cid);
}

static int pm_const_eq(const mochi_prism_tree_t *tree, pm_constant_id_t cid, const char *lit) {
    const pm_constant_t *c = pm_lookup_const(tree, cid);
    if (!c) return 0;
    size_t n = strlen(lit);
    return c->length == n && memcmp(c->start, lit, n) == 0;
}

static void pm_line_col(const uint8_t *source, size_t source_len, const uint8_t *ptr, int *line_out, int *col_out) {
    size_t off = (ptr && ptr >= source && ptr <= source + source_len) ? (size_t)(ptr - source) : 0;
    int line = 0;
    size_t last_nl = 0;
    int has_nl = 0;
    for (size_t i = 0; i < off; i++) {
        if (source[i] == '\n') {
            line++;
            last_nl = i;
            has_nl = 1;
        }
    }
    *line_out = line;
    *col_out = has_nl ? (int)(off - last_nl - 1) : (int)off;
}

static int pm_loc_is_heredoc(const pm_location_t *loc) {
    if (!loc || !loc->start || !loc->end) return 0;
    return (loc->end - loc->start) >= 2 && loc->start[0] == '<' && loc->start[1] == '<';
}

/* ---- 1. Fast validate_supported_ruby! (rejects non-heredoc subshell) ---- */

typedef struct {
    const mochi_prism_tree_t *tree;
    const char *method_ptr;
    size_t method_len;
    int found;
    int line;
    size_t start_off;
    size_t end_off;
    char method_buf[256];
} pm_subshell_ctx_t;

static bool pm_visit_subshell(const pm_node_t *node, void *data) {
    pm_subshell_ctx_t *ctx = (pm_subshell_ctx_t *)data;
    if (ctx->found) return false;

    const char *prev_ptr = ctx->method_ptr;
    size_t prev_len = ctx->method_len;
    if (PM_NODE_TYPE_P(node, PM_DEF_NODE)) {
        const pm_constant_t *c = pm_lookup_const(ctx->tree, ((const pm_def_node_t *)node)->name);
        if (c) {
            ctx->method_ptr = (const char *)c->start;
            ctx->method_len = c->length;
        }
    } else if (PM_NODE_TYPE_P(node, PM_X_STRING_NODE)) {
        const pm_x_string_node_t *x = (const pm_x_string_node_t *)node;
        if (!pm_loc_is_heredoc(&x->opening_loc)) {
            int line = 0, col = 0;
            pm_line_col(ctx->tree->source, ctx->tree->source_len, node->location.start, &line, &col);
            ctx->found = 1;
            ctx->line = line + 1;
            ctx->start_off = (size_t)(node->location.start - ctx->tree->source);
            ctx->end_off = (size_t)(node->location.end - ctx->tree->source);
            size_t mlen = ctx->method_len < sizeof(ctx->method_buf) - 1 ? ctx->method_len : sizeof(ctx->method_buf) - 1;
            if (ctx->method_ptr && mlen > 0) memcpy(ctx->method_buf, ctx->method_ptr, mlen);
            ctx->method_buf[mlen] = '\0';
            return false;
        }
    } else if (PM_NODE_TYPE_P(node, PM_INTERPOLATED_X_STRING_NODE)) {
        const pm_interpolated_x_string_node_t *x = (const pm_interpolated_x_string_node_t *)node;
        if (!pm_loc_is_heredoc(&x->opening_loc)) {
            int line = 0, col = 0;
            pm_line_col(ctx->tree->source, ctx->tree->source_len, node->location.start, &line, &col);
            ctx->found = 1;
            ctx->line = line + 1;
            ctx->start_off = (size_t)(node->location.start - ctx->tree->source);
            ctx->end_off = (size_t)(node->location.end - ctx->tree->source);
            size_t mlen = ctx->method_len < sizeof(ctx->method_buf) - 1 ? ctx->method_len : sizeof(ctx->method_buf) - 1;
            if (ctx->method_ptr && mlen > 0) memcpy(ctx->method_buf, ctx->method_ptr, mlen);
            ctx->method_buf[mlen] = '\0';
            return false;
        }
    }

    pm_visit_child_nodes(node, pm_visit_subshell, ctx);
    ctx->method_ptr = prev_ptr;
    ctx->method_len = prev_len;
    return false;
}

const char *mochi_prism_validate_supported_ruby(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (!tree || !tree->root) return "";
    pm_subshell_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.tree = tree;
    pm_visit_subshell(tree->root, &ctx);
    if (!ctx.found) return "";
    pm_out_reset();
    pm_buf_append_int(&g_pm_out, ctx.line);
    pm_buf_append_char(&g_pm_out, '\t');
    pm_buf_append(&g_pm_out, ctx.method_buf);
    pm_buf_append_char(&g_pm_out, '\t');
    pm_buf_append_int(&g_pm_out, (int)ctx.start_off);
    pm_buf_append_char(&g_pm_out, '\t');
    pm_buf_append_int(&g_pm_out, (int)ctx.end_off);
    return g_pm_out.data ? g_pm_out.data : "";
}

/* ---- 2. Fast ImportsExtractor.extract_import_calls ---- */

typedef struct {
    const mochi_prism_tree_t *tree;
    int has_error;
} pm_imports_ctx_t;

static bool pm_visit_imports(const pm_node_t *node, void *data) {
    pm_imports_ctx_t *ctx = (pm_imports_ctx_t *)data;
    if (ctx->has_error) return false;

    if (PM_NODE_TYPE_P(node, PM_CALL_NODE)) {
        const pm_call_node_t *call = (const pm_call_node_t *)node;
        const pm_constant_t *cname = pm_lookup_const(ctx->tree, call->name);
        if (cname) {
            int is_unsupported = 0;
            int is_supported = 0;
            if ((cname->length == 4 && memcmp(cname->start, "load", 4) == 0) ||
                (cname->length == 8 && memcmp(cname->start, "autoload", 8) == 0) ||
                (cname->length == 12 && memcmp(cname->start, "require_tree", 12) == 0) ||
                (cname->length == 18 && memcmp(cname->start, "require_dependency", 18) == 0)) {
                is_unsupported = 1;
            } else if ((cname->length == 7 && memcmp(cname->start, "require", 7) == 0) ||
                       (cname->length == 16 && memcmp(cname->start, "require_relative", 16) == 0)) {
                is_supported = 1;
            }

            if (is_unsupported) {
                int line = 0, col = 0;
                pm_line_col(ctx->tree->source, ctx->tree->source_len, node->location.start, &line, &col);
                pm_out_reset();
                pm_buf_append(&g_pm_out, "ERR\tUNSUPPORTED\t");
                pm_buf_append_len(&g_pm_out, (const char *)cname->start, cname->length);
                pm_buf_append_char(&g_pm_out, '\t');
                pm_buf_append_int(&g_pm_out, line + 1);
                pm_buf_append_char(&g_pm_out, '\t');
                pm_buf_append_int(&g_pm_out, col + 1);
                ctx->has_error = 1;
                return false;
            }
            if (is_supported) {
                int line = 0, col = 0;
                pm_line_col(ctx->tree->source, ctx->tree->source_len, node->location.start, &line, &col);
                const pm_arguments_node_t *args = call->arguments;
                if (!args || args->arguments.size != 1 || !PM_NODE_TYPE_P(args->arguments.nodes[0], PM_STRING_NODE)) {
                    const char *kind = "DYNAMIC";
                    if (args && args->arguments.size == 1 && PM_NODE_TYPE_P(args->arguments.nodes[0], PM_INTERPOLATED_STRING_NODE)) {
                        kind = "INTERPOLATED";
                    }
                    pm_out_reset();
                    pm_buf_append(&g_pm_out, "ERR\t");
                    pm_buf_append(&g_pm_out, kind);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_len(&g_pm_out, (const char *)cname->start, cname->length);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, line + 1);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, col + 1);
                    ctx->has_error = 1;
                    return false;
                }
                const pm_string_node_t *str = (const pm_string_node_t *)args->arguments.nodes[0];
                if (pm_loc_is_heredoc(&str->opening_loc)) {
                    pm_out_reset();
                    pm_buf_append(&g_pm_out, "ERR\tDYNAMIC\t");
                    pm_buf_append_len(&g_pm_out, (const char *)cname->start, cname->length);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, line + 1);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, col + 1);
                    ctx->has_error = 1;
                    return false;
                }
                const uint8_t *content_start = str->content_loc.start;
                size_t content_len = (content_start && str->content_loc.end >= content_start)
                    ? (size_t)(str->content_loc.end - content_start) : 0;
                if (content_len == 0) {
                    pm_out_reset();
                    pm_buf_append(&g_pm_out, "ERR\tEMPTY\t");
                    pm_buf_append_len(&g_pm_out, (const char *)cname->start, cname->length);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, line + 1);
                    pm_buf_append_char(&g_pm_out, '\t');
                    pm_buf_append_int(&g_pm_out, col + 1);
                    ctx->has_error = 1;
                    return false;
                }
                pm_buf_append_len(&g_pm_out, (const char *)cname->start, cname->length);
                pm_buf_append_char(&g_pm_out, '\t');
                pm_buf_append_int(&g_pm_out, line + 1);
                pm_buf_append_char(&g_pm_out, '\t');
                pm_buf_append_int(&g_pm_out, col + 1);
                pm_buf_append_char(&g_pm_out, '\t');
                pm_buf_append_len(&g_pm_out, (const char *)content_start, content_len);
                pm_buf_append_char(&g_pm_out, '\n');
            }
        }
    }

    pm_visit_child_nodes(node, pm_visit_imports, ctx);
    return false;
}

const char *mochi_prism_extract_imports_from_tree(const void *tree_ptr) {
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_out_reset();
    if (!tree || !tree->root) return "";
    pm_imports_ctx_t ctx = {tree, 0};
    pm_visit_imports(tree->root, &ctx);
    return g_pm_out.data ? g_pm_out.data : "";
}

const char *mochi_prism_extract_imports(const char *source, size_t len) {
    void *tree = mochi_prism_parse(source, len);
    if (!tree) return "";
    const char *res = mochi_prism_extract_imports_from_tree(tree);
    mochi_prism_tree_free(tree);
    return res;
}

/* ---- 3. Fast SourceSymbolExtractor.extract ---- */

typedef struct {
    const mochi_prism_tree_t *tree;
    char **exports;
    size_t export_count;
    size_t export_cap;
    char *scope;
    size_t scope_len;
    size_t scope_cap;
} pm_sym_ctx_t;

static void pm_sym_push_export(pm_sym_ctx_t *ctx, const char *s, size_t n) {
    if (n == 0) return;
    while (n > 0 && (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n')) { s++; n--; }
    while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\r' || s[n - 1] == '\n')) n--;
    if (n == 0) return;
    for (size_t i = 0; i < ctx->export_count; i++) {
        if (strlen(ctx->exports[i]) == n && memcmp(ctx->exports[i], s, n) == 0) return;
    }
    if (ctx->export_count == ctx->export_cap) {
        size_t new_cap = ctx->export_cap ? ctx->export_cap * 2 : 16;
        char **next = (char **)realloc(ctx->exports, new_cap * sizeof(char *));
        if (!next) return;
        ctx->exports = next;
        ctx->export_cap = new_cap;
    }
    char *copy = (char *)malloc(n + 1);
    if (!copy) return;
    memcpy(copy, s, n);
    copy[n] = '\0';
    ctx->exports[ctx->export_count++] = copy;
}

static int pm_sym_has_export(const pm_sym_ctx_t *ctx, const char *s, size_t n) {
    for (size_t i = 0; i < ctx->export_count; i++) {
        if (strlen(ctx->exports[i]) == n && memcmp(ctx->exports[i], s, n) == 0) return 1;
    }
    return 0;
}

static void pm_sym_qualify(const pm_sym_ctx_t *ctx, const char *name, size_t name_len, char *buf, size_t buf_sz, size_t *out_len) {
    if (name_len >= 2 && name[0] == ':' && name[1] == ':') {
        size_t n = name_len - 2;
        if (n >= buf_sz) n = buf_sz - 1;
        memcpy(buf, name + 2, n);
        buf[n] = '\0';
        *out_len = n;
        return;
    }
    if (ctx->scope_len == 0) {
        size_t n = name_len < buf_sz - 1 ? name_len : buf_sz - 1;
        memcpy(buf, name, n);
        buf[n] = '\0';
        *out_len = n;
        return;
    }
    size_t pos = 0;
    size_t sl = ctx->scope_len < buf_sz - 1 ? ctx->scope_len : buf_sz - 1;
    memcpy(buf, ctx->scope, sl);
    pos = sl;
    if (pos + 2 < buf_sz) { buf[pos++] = ':'; buf[pos++] = ':'; }
    size_t nl = name_len < buf_sz - 1 - pos ? name_len : buf_sz - 1 - pos;
    memcpy(buf + pos, name, nl);
    pos += nl;
    buf[pos] = '\0';
    *out_len = pos;
}

static void pm_node_slice(const pm_node_t *node, const char **ptr, size_t *len) {
    if (!node || !node->location.start || !node->location.end || node->location.end < node->location.start) {
        *ptr = "";
        *len = 0;
        return;
    }
    *ptr = (const char *)node->location.start;
    *len = (size_t)(node->location.end - node->location.start);
}

static bool pm_visit_exports(const pm_node_t *node, void *data) {
    pm_sym_ctx_t *ctx = (pm_sym_ctx_t *)data;
    size_t saved_len = ctx->scope_len;
    char qual[512];
    size_t qlen = 0;

    if (PM_NODE_TYPE_P(node, PM_CLASS_NODE)) {
        const pm_node_t *cpath = ((const pm_class_node_t *)node)->constant_path;
        if (cpath) {
            const char *p = NULL; size_t n = 0;
            pm_node_slice(cpath, &p, &n);
            pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
            if (qlen >= ctx->scope_cap) {
                size_t nc = qlen + 128;
                char *ns = (char *)realloc(ctx->scope, nc);
                if (ns) { ctx->scope = ns; ctx->scope_cap = nc; }
            }
            if (ctx->scope && qlen < ctx->scope_cap) {
                memcpy(ctx->scope, qual, qlen);
                ctx->scope[qlen] = '\0';
                ctx->scope_len = qlen;
            }
            pm_sym_push_export(ctx, qual, qlen);
        }
    } else if (PM_NODE_TYPE_P(node, PM_MODULE_NODE)) {
        const pm_node_t *cpath = ((const pm_module_node_t *)node)->constant_path;
        if (cpath) {
            const char *p = NULL; size_t n = 0;
            pm_node_slice(cpath, &p, &n);
            pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
            if (qlen >= ctx->scope_cap) {
                size_t nc = qlen + 128;
                char *ns = (char *)realloc(ctx->scope, nc);
                if (ns) { ctx->scope = ns; ctx->scope_cap = nc; }
            }
            if (ctx->scope && qlen < ctx->scope_cap) {
                memcpy(ctx->scope, qual, qlen);
                ctx->scope[qlen] = '\0';
                ctx->scope_len = qlen;
            }
            pm_sym_push_export(ctx, qual, qlen);
        }
    } else if (PM_NODE_TYPE_P(node, PM_CONSTANT_WRITE_NODE)) {
        const pm_constant_t *c = pm_lookup_const(ctx->tree, ((const pm_constant_write_node_t *)node)->name);
        if (c) {
            pm_sym_qualify(ctx, (const char *)c->start, c->length, qual, sizeof(qual), &qlen);
            pm_sym_push_export(ctx, qual, qlen);
        }
    } else if (PM_NODE_TYPE_P(node, PM_CONSTANT_PATH_WRITE_NODE)) {
        const pm_constant_path_node_t *target = ((const pm_constant_path_write_node_t *)node)->target;
        if (target) {
            const char *p = NULL; size_t n = 0;
            pm_node_slice((const pm_node_t *)target, &p, &n);
            pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
            pm_sym_push_export(ctx, qual, qlen);
        }
    }

    pm_visit_child_nodes(node, pm_visit_exports, ctx);
    ctx->scope_len = saved_len;
    if (ctx->scope) ctx->scope[saved_len] = '\0';
    return false;
}

static void pm_emit_line(char kind, const char *s, size_t n) {
    while (n > 0 && (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n')) { s++; n--; }
    while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\r' || s[n - 1] == '\n')) n--;
    if (n == 0) return;
    pm_buf_append_char(&g_pm_out, kind);
    pm_buf_append_char(&g_pm_out, '\t');
    pm_buf_append_len(&g_pm_out, s, n);
    pm_buf_append_char(&g_pm_out, '\n');
}

static bool pm_visit_refs(const pm_node_t *node, void *data) {
    pm_sym_ctx_t *ctx = (pm_sym_ctx_t *)data;
    size_t saved_len = ctx->scope_len;
    char qual[512];
    size_t qlen = 0;

    switch (PM_NODE_TYPE(node)) {
        case PM_CLASS_NODE: {
            const pm_node_t *cpath = ((const pm_class_node_t *)node)->constant_path;
            if (cpath) {
                const char *p = NULL; size_t n = 0;
                pm_node_slice(cpath, &p, &n);
                pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
                if (qlen >= ctx->scope_cap) {
                    size_t nc = qlen + 128;
                    char *ns = (char *)realloc(ctx->scope, nc);
                    if (ns) { ctx->scope = ns; ctx->scope_cap = nc; }
                }
                if (ctx->scope && qlen < ctx->scope_cap) {
                    memcpy(ctx->scope, qual, qlen);
                    ctx->scope[qlen] = '\0';
                    ctx->scope_len = qlen;
                }
            }
            break;
        }
        case PM_MODULE_NODE: {
            const pm_node_t *cpath = ((const pm_module_node_t *)node)->constant_path;
            if (cpath) {
                const char *p = NULL; size_t n = 0;
                pm_node_slice(cpath, &p, &n);
                pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
                if (qlen >= ctx->scope_cap) {
                    size_t nc = qlen + 128;
                    char *ns = (char *)realloc(ctx->scope, nc);
                    if (ns) { ctx->scope = ns; ctx->scope_cap = nc; }
                }
                if (ctx->scope && qlen < ctx->scope_cap) {
                    memcpy(ctx->scope, qual, qlen);
                    ctx->scope[qlen] = '\0';
                    ctx->scope_len = qlen;
                }
            }
            break;
        }
        case PM_CONSTANT_READ_NODE:
        case PM_CONSTANT_TARGET_NODE: {
            const char *p = NULL; size_t n = 0;
            pm_node_slice(node, &p, &n);
            pm_sym_qualify(ctx, p, n, qual, sizeof(qual), &qlen);
            if (pm_sym_has_export(ctx, qual, qlen)) {
                pm_emit_line('R', qual, qlen);
            } else {
                pm_emit_line('R', p, n);
            }
            break;
        }
        case PM_CONSTANT_PATH_NODE:
        case PM_CONSTANT_PATH_TARGET_NODE: {
            const char *p = NULL; size_t n = 0;
            pm_node_slice(node, &p, &n);
            pm_emit_line('R', p, n);
            const char *sep = NULL;
            for (size_t i = 0; i + 1 < n; i++) {
                if (p[i] == ':' && p[i + 1] == ':') { sep = p + i; break; }
            }
            if (sep) {
                pm_emit_line('R', p, (size_t)(sep - p));
            } else {
                pm_emit_line('R', p, n);
            }
            return false;
        }
        case PM_CALL_NODE: {
            const pm_call_node_t *call = (const pm_call_node_t *)node;
            if (call->receiver) {
                if (pm_const_eq(ctx->tree, call->name, "sum")) pm_emit_line('M', "sum", 3);
                else if (pm_const_eq(ctx->tree, call->name, "min")) pm_emit_line('M', "min", 3);
                else if (pm_const_eq(ctx->tree, call->name, "max")) pm_emit_line('M', "max", 3);
            }
            break;
        }
        default:
            break;
    }

    pm_visit_child_nodes(node, pm_visit_refs, ctx);
    ctx->scope_len = saved_len;
    if (ctx->scope) ctx->scope[saved_len] = '\0';
    return false;
}

const char *mochi_prism_extract_symbols(const char *source, size_t len) {
    void *tree_ptr = mochi_prism_parse(source, len);
    pm_out_reset();
    if (!tree_ptr) return "";
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    if (tree->root) {
        pm_sym_ctx_t ctx;
        memset(&ctx, 0, sizeof(ctx));
        ctx.tree = tree;
        ctx.scope_cap = 128;
        ctx.scope = (char *)calloc(1, ctx.scope_cap);

        pm_visit_exports(tree->root, &ctx);
        for (size_t i = 0; i < ctx.export_count; i++) {
            pm_emit_line('E', ctx.exports[i], strlen(ctx.exports[i]));
        }
        ctx.scope_len = 0;
        if (ctx.scope) ctx.scope[0] = '\0';
        pm_visit_refs(tree->root, &ctx);

        for (size_t i = 0; i < ctx.export_count; i++) free(ctx.exports[i]);
        free(ctx.exports);
        free(ctx.scope);
    }
    mochi_prism_tree_free(tree_ptr);
    return g_pm_out.data ? g_pm_out.data : "";
}

/* ---- 3b. Combined imports + symbols in ONE parse for PackageGraph ---- */

static void pm_extract_imports_and_symbols_into_out(const mochi_prism_tree_t *tree) {
    pm_out_reset();
    if (!tree || !tree->root) return;
    pm_imports_ctx_t ictx = {tree, 0};
    pm_visit_imports(tree->root, &ictx);
    if (!ictx.has_error) {
        size_t import_len = g_pm_out.len;
        char *imports_copy = NULL;
        if (import_len > 0 && g_pm_out.data) {
            imports_copy = (char *)malloc(import_len + 1);
            if (imports_copy) memcpy(imports_copy, g_pm_out.data, import_len + 1);
        }
        pm_out_reset();
        if (imports_copy) {
            const char *cur = imports_copy;
            const char *end = imports_copy + import_len;
            while (cur < end) {
                const char *nl = (const char *)memchr(cur, '\n', (size_t)(end - cur));
                size_t l = nl ? (size_t)(nl - cur) : (size_t)(end - cur);
                if (l > 0) {
                    pm_buf_append(&g_pm_out, "I\t");
                    pm_buf_append_len(&g_pm_out, cur, l);
                    pm_buf_append_char(&g_pm_out, '\n');
                }
                cur = nl ? nl + 1 : end;
            }
            free(imports_copy);
        }
        pm_sym_ctx_t sctx;
        memset(&sctx, 0, sizeof(sctx));
        sctx.tree = tree;
        sctx.scope_cap = 128;
        sctx.scope = (char *)calloc(1, sctx.scope_cap);

        pm_visit_exports(tree->root, &sctx);
        for (size_t i = 0; i < sctx.export_count; i++) {
            pm_emit_line('E', sctx.exports[i], strlen(sctx.exports[i]));
        }
        sctx.scope_len = 0;
        if (sctx.scope) sctx.scope[0] = '\0';
        pm_visit_refs(tree->root, &sctx);

        for (size_t i = 0; i < sctx.export_count; i++) free(sctx.exports[i]);
        free(sctx.exports);
        free(sctx.scope);
    }
}

const char *mochi_prism_extract_imports_and_symbols_from_tree(const void *tree_ptr) {
    pm_out_reset();
    if (!tree_ptr) return "";
    pm_extract_imports_and_symbols_into_out((const mochi_prism_tree_t *)tree_ptr);
    return g_pm_out.data ? g_pm_out.data : "";
}

const char *mochi_prism_extract_imports_and_symbols(const char *source, size_t len) {
    void *tree_ptr = mochi_prism_parse(source, len);
    pm_out_reset();
    if (!tree_ptr) return "";
    pm_extract_imports_and_symbols_into_out((const mochi_prism_tree_t *)tree_ptr);
    mochi_prism_tree_free(tree_ptr);
    return g_pm_out.data ? g_pm_out.data : "";
}

typedef struct {
    const mochi_prism_tree_t *tree;
    const char *err;
} pm_expr_val_ctx_t;

static bool pm_visit_validate_expr(const pm_node_t *node, void *data) {
    pm_expr_val_ctx_t *ctx = (pm_expr_val_ctx_t *)data;
    if (!node || ctx->err) return false;
    switch (PM_NODE_TYPE(node)) {
        case PM_LOCAL_VARIABLE_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_WRITE_NODE:
        case PM_CLASS_VARIABLE_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_WRITE_NODE:
        case PM_CONSTANT_WRITE_NODE:
        case PM_CONSTANT_PATH_WRITE_NODE:
        case PM_MULTI_WRITE_NODE:
        case PM_CALL_AND_WRITE_NODE:
        case PM_CALL_OR_WRITE_NODE:
        case PM_CALL_OPERATOR_WRITE_NODE:
        case PM_INDEX_AND_WRITE_NODE:
        case PM_INDEX_OR_WRITE_NODE:
        case PM_INDEX_OPERATOR_WRITE_NODE:
        case PM_LOCAL_VARIABLE_AND_WRITE_NODE:
        case PM_LOCAL_VARIABLE_OR_WRITE_NODE:
        case PM_LOCAL_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_AND_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_OR_WRITE_NODE:
        case PM_INSTANCE_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_CLASS_VARIABLE_AND_WRITE_NODE:
        case PM_CLASS_VARIABLE_OR_WRITE_NODE:
        case PM_CLASS_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_AND_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_OR_WRITE_NODE:
        case PM_GLOBAL_VARIABLE_OPERATOR_WRITE_NODE:
        case PM_CONSTANT_AND_WRITE_NODE:
        case PM_CONSTANT_OR_WRITE_NODE:
        case PM_CONSTANT_OPERATOR_WRITE_NODE:
        case PM_CONSTANT_PATH_AND_WRITE_NODE:
        case PM_CONSTANT_PATH_OR_WRITE_NODE:
        case PM_CONSTANT_PATH_OPERATOR_WRITE_NODE:
        case PM_X_STRING_NODE:
        case PM_INTERPOLATED_X_STRING_NODE:
        case PM_BLOCK_NODE:
        case PM_LAMBDA_NODE:
        case PM_DEF_NODE:
        case PM_CLASS_NODE:
        case PM_MODULE_NODE:
        case PM_SINGLETON_CLASS_NODE:
        case PM_UNLESS_NODE:
        case PM_CASE_NODE:
        case PM_CASE_MATCH_NODE:
        case PM_WHILE_NODE:
        case PM_UNTIL_NODE:
        case PM_FOR_NODE:
        case PM_BEGIN_NODE:
        case PM_RESCUE_NODE:
        case PM_RESCUE_MODIFIER_NODE:
        case PM_ENSURE_NODE:
        case PM_RETURN_NODE:
        case PM_YIELD_NODE:
        case PM_BREAK_NODE:
        case PM_NEXT_NODE:
        case PM_REDO_NODE:
        case PM_RETRY_NODE:
        case PM_SUPER_NODE:
        case PM_FORWARDING_SUPER_NODE:
        case PM_FORWARDING_ARGUMENTS_NODE:
            ctx->err = "FALLBACK";
            return false;
        case PM_IF_NODE: {
            const pm_if_node_t *ifn = (const pm_if_node_t *)node;
            if (ifn->if_keyword_loc.start != NULL) {
                ctx->err = "FALLBACK";
                return false;
            }
            break;
        }
        case PM_CALL_NODE: {
            const pm_call_node_t *cn = (const pm_call_node_t *)node;
            if (cn->receiver && PM_NODE_TYPE_P(cn->receiver, PM_CONSTANT_READ_NODE)) {
                const pm_constant_read_node_t *rn = (const pm_constant_read_node_t *)cn->receiver;
                if (pm_const_eq(ctx->tree, rn->name, "Mochi") && pm_const_eq(ctx->tree, cn->name, "raw")) {
                    ctx->err = "FALLBACK";
                    return false;
                }
            }
            break;
        }
        default:
            break;
    }
    pm_visit_child_nodes(node, pm_visit_validate_expr, ctx);
    return false;
}

const char *mochi_prism_validate_expr(const char *source, size_t len) {
    if (!source || len == 0) return "";
    void *tree_ptr = mochi_prism_parse(source, len);
    if (!tree_ptr) return "FALLBACK";
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    const char *res = "";
    if (tree->parser.error_list.size > 0) {
        res = "FALLBACK";
    } else if (!tree->root || !PM_NODE_TYPE_P(tree->root, PM_PROGRAM_NODE)) {
        res = "FALLBACK";
    } else {
        const pm_statements_node_t *stmts = ((const pm_program_node_t *)tree->root)->statements;
        if (!stmts || stmts->body.size != 1) {
            res = "FALLBACK";
        } else {
            pm_expr_val_ctx_t ctx = {tree, NULL};
            pm_visit_validate_expr(stmts->body.nodes[0], &ctx);
            if (ctx.err) res = ctx.err;
        }
    }
    mochi_prism_tree_free(tree_ptr);
    return res;
}

typedef struct {
    size_t start;
    size_t end;
} pm_range_t;

typedef struct {
    const mochi_prism_tree_t *tree;
    pm_range_t *ranges;
    size_t count;
    size_t cap;
    int redo_line;
} pm_prep_ctx_t;

static void pm_prep_add_range(pm_prep_ctx_t *ctx, const pm_node_t *node) {
    if (!node || !node->location.start || !node->location.end || node->location.end <= node->location.start) return;
    size_t s = (size_t)(node->location.start - ctx->tree->source);
    size_t e = (size_t)(node->location.end - ctx->tree->source);
    if (ctx->count == ctx->cap) {
        size_t nc = ctx->cap ? ctx->cap * 2 : 16;
        pm_range_t *nr = (pm_range_t *)realloc(ctx->ranges, nc * sizeof(pm_range_t));
        if (!nr) return;
        ctx->ranges = nr;
        ctx->cap = nc;
    }
    ctx->ranges[ctx->count].start = s;
    ctx->ranges[ctx->count].end = e;
    ctx->count++;
}

static int pm_is_static_import_call(const mochi_prism_tree_t *tree, const pm_node_t *node) {
    if (!PM_NODE_TYPE_P(node, PM_CALL_NODE)) return 0;
    const pm_call_node_t *call = (const pm_call_node_t *)node;
    if (call->receiver) return 0;
    if (!pm_const_eq(tree, call->name, "require") && !pm_const_eq(tree, call->name, "require_relative")) return 0;
    const pm_arguments_node_t *args = call->arguments;
    if (!args || args->arguments.size != 1) return 0;
    return PM_NODE_TYPE_P(args->arguments.nodes[0], PM_STRING_NODE) ? 1 : 0;
}

static int pm_is_class_metadata_stmt(const mochi_prism_tree_t *tree, const pm_node_t *node) {
    switch (PM_NODE_TYPE(node)) {
        case PM_INSTANCE_VARIABLE_READ_NODE:
        case PM_INSTANCE_VARIABLE_TARGET_NODE:
        case PM_INSTANCE_VARIABLE_WRITE_NODE:
            return 1;
        case PM_CALL_NODE: {
            const pm_call_node_t *call = (const pm_call_node_t *)node;
            if (call->receiver) return 0;
            return (pm_const_eq(tree, call->name, "prop") || pm_const_eq(tree, call->name, "event")) ? 1 : 0;
        }
        default:
            return 0;
    }
}

static bool pm_visit_prep(const pm_node_t *node, void *data) {
    pm_prep_ctx_t *ctx = (pm_prep_ctx_t *)data;
    if (ctx->redo_line >= 0) return false;

    if (PM_NODE_TYPE_P(node, PM_REDO_NODE)) {
        int line = 0, col = 0;
        pm_line_col(ctx->tree->source, ctx->tree->source_len, node->location.start, &line, &col);
        ctx->redo_line = line;
        return false;
    }

    if (PM_NODE_TYPE_P(node, PM_CLASS_NODE) || PM_NODE_TYPE_P(node, PM_MODULE_NODE)) {
        const pm_node_t *body = PM_NODE_TYPE_P(node, PM_CLASS_NODE)
            ? ((const pm_class_node_t *)node)->body
            : ((const pm_module_node_t *)node)->body;
        if (body && PM_NODE_TYPE_P(body, PM_STATEMENTS_NODE)) {
            const pm_statements_node_t *stmts = (const pm_statements_node_t *)body;
            for (size_t i = 0; i < stmts->body.size; i++) {
                const pm_node_t *child = stmts->body.nodes[i];
                if (pm_is_class_metadata_stmt(ctx->tree, child)) {
                    pm_prep_add_range(ctx, child);
                }
            }
        } else if (body && pm_is_class_metadata_stmt(ctx->tree, body)) {
            pm_prep_add_range(ctx, body);
        }
    }

    pm_visit_child_nodes(node, pm_visit_prep, ctx);
    return false;
}

const char *mochi_prism_gvm_prepare(const char *source, size_t len) {
    void *tree_ptr = mochi_prism_parse(source, len);
    pm_out_reset();
    if (!tree_ptr) return "OK\n";
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_prep_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.tree = tree;
    ctx.redo_line = -1;

    if (tree->root && PM_NODE_TYPE_P(tree->root, PM_PROGRAM_NODE)) {
        const pm_statements_node_t *stmts = ((const pm_program_node_t *)tree->root)->statements;
        if (stmts) {
            for (size_t i = 0; i < stmts->body.size; i++) {
                if (pm_is_static_import_call(tree, stmts->body.nodes[i])) {
                    pm_prep_add_range(&ctx, stmts->body.nodes[i]);
                }
            }
        }
        pm_visit_prep(tree->root, &ctx);
    }

    if (ctx.redo_line >= 0) {
        pm_buf_append(&g_pm_out, "REDO\t");
        pm_buf_append_int(&g_pm_out, ctx.redo_line);
    } else {
        pm_buf_append(&g_pm_out, "OK\n");
        for (size_t i = 0; i < ctx.count; i++) {
            pm_buf_append_int(&g_pm_out, (int)ctx.ranges[i].start);
            pm_buf_append_char(&g_pm_out, ',');
            pm_buf_append_int(&g_pm_out, (int)ctx.ranges[i].end);
            pm_buf_append_char(&g_pm_out, '\n');
        }
    }

    free(ctx.ranges);
    mochi_prism_tree_free(tree_ptr);
    return g_pm_out.data ? g_pm_out.data : "OK\n";
}

static int pm_range_cmp(const void *a, const void *b) {
    const pm_range_t *ra = (const pm_range_t *)a;
    const pm_range_t *rb = (const pm_range_t *)b;
    if (ra->start < rb->start) return -1;
    if (ra->start > rb->start) return 1;
    if (ra->end < rb->end) return -1;
    if (ra->end > rb->end) return 1;
    return 0;
}

const char *mochi_prism_gvm_prepare_blanked(const char *source, size_t len) {
    void *tree_ptr = mochi_prism_parse(source, len);
    pm_out_reset();
    if (!tree_ptr) {
        pm_buf_append(&g_pm_out, "OK\n");
        if (source && len > 0) pm_buf_append_len(&g_pm_out, source, len);
        return g_pm_out.data ? g_pm_out.data : "OK\n";
    }
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_prep_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.tree = tree;
    ctx.redo_line = -1;

    if (tree->root && PM_NODE_TYPE_P(tree->root, PM_PROGRAM_NODE)) {
        const pm_statements_node_t *stmts = ((const pm_program_node_t *)tree->root)->statements;
        if (stmts) {
            for (size_t i = 0; i < stmts->body.size; i++) {
                if (pm_is_static_import_call(tree, stmts->body.nodes[i])) {
                    pm_prep_add_range(&ctx, stmts->body.nodes[i]);
                }
            }
        }
        pm_visit_prep(tree->root, &ctx);
    }

    if (ctx.redo_line >= 0) {
        pm_buf_append(&g_pm_out, "REDO\t");
        pm_buf_append_int(&g_pm_out, ctx.redo_line);
    } else {
        pm_buf_append(&g_pm_out, "OK\n");
        pm_buf_append_len(&g_pm_out, (const char *)tree->source, tree->source_len);
        if (ctx.count > 0 && g_pm_out.data && g_pm_out.len >= 3 + tree->source_len) {
            qsort(ctx.ranges, ctx.count, sizeof(pm_range_t), pm_range_cmp);
            char *dst = g_pm_out.data + 3;
            size_t cursor = 0;
            for (size_t i = 0; i < ctx.count; i++) {
                size_t s = ctx.ranges[i].start;
                size_t e = ctx.ranges[i].end;
                if (e <= cursor) continue;
                if (s < cursor) s = cursor;
                if (e > tree->source_len) e = tree->source_len;
                for (size_t p = s; p < e; p++) {
                    if (dst[p] != '\n') dst[p] = ' ';
                }
                cursor = e;
            }
        }
    }

    free(ctx.ranges);
    mochi_prism_tree_free(tree_ptr);
    return g_pm_out.data ? g_pm_out.data : "OK\n";
}

/* ---- 5. Fast InjectUtils.find_class_end_line_start ---- */

typedef struct {
    const mochi_prism_tree_t *tree;
    const char *target_name;
    size_t target_len;
    int found_end;
} pm_find_class_ctx_t;

static bool pm_visit_find_class(const pm_node_t *node, void *data) {
    pm_find_class_ctx_t *ctx = (pm_find_class_ctx_t *)data;
    if (ctx->found_end >= 0) return false;
    if (PM_NODE_TYPE_P(node, PM_CLASS_NODE)) {
        const pm_node_t *cpath = ((const pm_class_node_t *)node)->constant_path;
        if (cpath) {
            const char *p = NULL; size_t n = 0;
            pm_node_slice(cpath, &p, &n);
            if (n == ctx->target_len && memcmp(p, ctx->target_name, n) == 0) {
                ctx->found_end = offset_from_ptr(ctx->tree, node->location.end);
                return false;
            }
        }
    }
    pm_visit_child_nodes(node, pm_visit_find_class, ctx);
    return false;
}

int mochi_prism_find_class_end(const char *source, size_t len, const char *class_name) {
    if (!class_name) return -1;
    void *tree_ptr = mochi_prism_parse(source, len);
    if (!tree_ptr) return -1;
    const mochi_prism_tree_t *tree = (const mochi_prism_tree_t *)tree_ptr;
    pm_find_class_ctx_t ctx = {tree, class_name, strlen(class_name), -1};
    if (tree->root) pm_visit_find_class(tree->root, &ctx);
    mochi_prism_tree_free(tree_ptr);
    return ctx.found_end;
}
