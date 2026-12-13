#ifndef ATOMICGRAPH_ATG_C_H
#define ATOMICGRAPH_ATG_C_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =========================================================================
 * ABI Versioning
 * ========================================================================= */

#define ATG_ABI_VERSION_MAJOR 1u
#define ATG_ABI_VERSION_MINOR 0u

void atg_abi_version(uint32_t* out_major, uint32_t* out_minor);

/* =========================================================================
 * Opaque Handles & Identifiers
 * ========================================================================= */

typedef struct atg_graph atg_graph_t;
typedef struct atg_eval_ctx atg_eval_ctx_t;

typedef uint64_t atg_subgraph_id_t;
typedef uint64_t atg_attr_id_t;
typedef uint64_t atg_type_id_t;

#define ATG_SUBGRAPH_NIL ((atg_subgraph_id_t)0u)
#define ATG_ATTR_NIL     ((atg_attr_id_t)0u)
#define ATG_TYPE_NIL     ((atg_type_id_t)0u)

/* =========================================================================
 * Status Codes (no C++ exceptions cross the ABI boundary)
 *
 * Native abort vs Swift adapter contract:
 *  - ATG_OK:                    Success.
 *  - ATG_ERR_INVALID_ARG:       Native: undefined/assert on null pointer or bad alignment.
 *                               Swift adapter: preconditionFailure (programmer error).
 *  - ATG_ERR_INVALID_HANDLE:    Native: aborts (precondition/trap) on dead/nil handle.
 *                               Swift adapter: fatalError / preconditionFailure.
 *  - ATG_ERR_GRAPH_INVALIDATED: Native: aborts on invalidated graph use.
 *                               Swift adapter: fatalError / preconditionFailure.
 *  - ATG_ERR_TYPE_MISMATCH:     Native: aborts on type mismatch (AGGraphVerifyType / value).
 *                               Swift adapter: preconditionFailure.
 *  - ATG_ERR_CYCLE:             Native: aborts (preconditionFailure) on attribute/indirect cycle.
 *                               Swift adapter: fatalError.
 *  - ATG_ERR_NO_VALUE:          Native: aborts (preconditionFailure) reading uninitialized external/rule.
 *                               Swift adapter: fatalError.
 *  - ATG_ERR_WRITE_DURING_UPDATE: Native: aborts writing an input with readers during update.
 *                               Swift adapter: preconditionFailure.
 *  - ATG_ERR_OUT_OF_RANGE:      Native: aborts on out-of-bounds index.
 *                               Swift adapter: preconditionFailure.
 *  - ATG_ERR_INTERNAL:          Native: aborts on unexpected internal invariant violation.
 *                               Swift adapter: fatalError.
 * ========================================================================= */

typedef enum atg_status_t {
    ATG_OK = 0,
    ATG_ERR_INVALID_ARG = 1,
    ATG_ERR_INVALID_HANDLE = 2,
    ATG_ERR_GRAPH_INVALIDATED = 3,
    ATG_ERR_TYPE_MISMATCH = 4,
    ATG_ERR_CYCLE = 5,
    ATG_ERR_NO_VALUE = 6,
    ATG_ERR_WRITE_DURING_UPDATE = 7,
    ATG_ERR_OUT_OF_RANGE = 8,
    ATG_ERR_INTERNAL = 9
} atg_status_t;

/* Returns a thread-local diagnostic message for the last error (never NULL; borrowed). */
const char* atg_last_error_message(void);

/* =========================================================================
 * Comparison Modes (exact values matching native AttributeGraph & SwiftAttributeGraph)
 * ========================================================================= */

typedef enum atg_compare_mode_t {
    ATG_COMPARE_BITWISE = 0,
    ATG_COMPARE_INDIRECT = 1,
    ATG_COMPARE_EQUATABLE_UNLESS_POD = 2,
    ATG_COMPARE_EQUATABLE_ALWAYS = 3
} atg_compare_mode_t;

/* =========================================================================
 * Type Descriptors
 * ========================================================================= */

enum {
    ATG_TYPE_FLAG_NONE = 0u,
    ATG_TYPE_FLAG_POD  = 1u << 0
};

typedef void (*atg_copy_init_fn)(void* dst, const void* src, void* type_ctx);
typedef void (*atg_destroy_value_fn)(void* ptr, void* type_ctx);
typedef bool (*atg_equal_fn)(const void* lhs, const void* rhs, void* type_ctx);
typedef void (*atg_destroy_ctx_fn)(void* ctx);

typedef struct atg_type_desc_t {
    uint32_t struct_size; /* Must be sizeof(atg_type_desc_t). */
    size_t size;
    size_t align;
    uint32_t flags;       /* Bitmask of ATG_TYPE_FLAG_*. */
    const char* name;     /* Optional UTF-8 name (copied by engine). */
    atg_copy_init_fn copy_init;       /* NULL allowed when POD (uses memcpy). */
    atg_destroy_value_fn destroy;     /* NULL allowed when POD (no-op). */
    atg_equal_fn equal;               /* Language equality; engine handles byte comparison. */
    void* type_ctx;                   /* Opaque context owned by engine once registered. */
    atg_destroy_ctx_fn destroy_ctx;   /* Optional destructor for type_ctx. */
} atg_type_desc_t;

/* =========================================================================
 * Rule & ResumableRule Descriptors
 * ========================================================================= */

typedef void (*atg_rule_eval_fn)(atg_eval_ctx_t* ctx, void* rule_ctx);

typedef struct atg_rule_desc_t {
    uint32_t struct_size; /* Must be sizeof(atg_rule_desc_t). */
    atg_type_id_t value_type;
    atg_compare_mode_t compare_mode;
    atg_rule_eval_fn eval;
    void* rule_ctx;                 /* Owned by engine once created. */
    atg_destroy_ctx_fn destroy_ctx; /* Optional destructor for rule_ctx. */
    const void* initial_value;      /* Optional initial value (copied via copy_init). */
} atg_rule_desc_t;

typedef enum atg_rule_step_kind_t {
    ATG_RULE_STEP_FINISHED = 0,
    ATG_RULE_STEP_NEEDS_INPUT = 1
} atg_rule_step_kind_t;

typedef struct atg_rule_step_t {
    atg_rule_step_kind_t kind;
    atg_attr_id_t input;
} atg_rule_step_t;

typedef atg_rule_step_t (*atg_resumable_rule_fn)(atg_eval_ctx_t* ctx, void* rule_ctx);

typedef struct atg_resumable_rule_desc_t {
    uint32_t struct_size; /* Must be sizeof(atg_resumable_rule_desc_t). */
    atg_type_id_t value_type;
    atg_compare_mode_t compare_mode;
    atg_resumable_rule_fn resume;
    void* rule_ctx;                 /* Owned by engine once created. */
    atg_destroy_ctx_fn destroy_ctx; /* Optional destructor for rule_ctx. */
    const void* initial_value;      /* Optional initial value (copied via copy_init). */
} atg_resumable_rule_desc_t;

/* =========================================================================
 * Block 1 Functions
 * ========================================================================= */

/* Graph lifecycle (caller owns atg_graph_t* and releases it via atg_graph_destroy). */
atg_status_t atg_graph_create(atg_graph_t** out_graph);
void atg_graph_destroy(atg_graph_t* graph);
atg_status_t atg_graph_invalidate(atg_graph_t* graph);
atg_status_t atg_graph_root_subgraph(const atg_graph_t* graph, atg_subgraph_id_t* out_root);

/* Type registration. */
atg_status_t atg_type_register(atg_graph_t* graph, const atg_type_desc_t* desc, atg_type_id_t* out_type);

/* Subgraphs. */
atg_status_t atg_subgraph_create(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph);
atg_status_t atg_subgraph_invalidate(atg_graph_t* graph, atg_subgraph_id_t subgraph);
atg_status_t atg_subgraph_is_valid(const atg_graph_t* graph, atg_subgraph_id_t subgraph, bool* out_valid);
atg_status_t atg_subgraph_add_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child, uint8_t tag);
atg_status_t atg_subgraph_remove_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child);

/* Attributes: input, rule, resumable rule. */
atg_status_t atg_attr_create_input(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_type_id_t value_type,
    atg_compare_mode_t compare_mode,
    const void* initial_value,
    atg_attr_id_t* out_attr);

atg_status_t atg_attr_create_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

atg_status_t atg_attr_create_resumable_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_resumable_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

/* External read & write.
 * atg_attr_get_value copies the value into uninitialized caller memory `out_value`
 * via the type's copy_init; the caller owns `out_value` and must destroy it. */
atg_status_t atg_attr_get_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value);

atg_status_t atg_attr_set_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void* new_value,
    bool* out_changed);

/* Evaluation context operations (valid only inside rule/resumable callbacks). */
atg_status_t atg_eval_read(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value);

atg_status_t atg_eval_poll(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_ready);

atg_status_t atg_eval_set_output(
    atg_eval_ctx_t* ctx,
    const void* value);

#ifdef __cplusplus
}
#endif

#endif /* ATOMICGRAPH_ATG_C_H */
