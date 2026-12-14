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
#define ATG_ABI_VERSION_MINOR 3u

void atg_abi_version(uint32_t* out_major, uint32_t* out_minor);

/* =========================================================================
 * Opaque Handles & Identifiers
 * ========================================================================= */

typedef struct atg_graph atg_graph_t;
typedef struct atg_context atg_context_t;
typedef struct atg_eval_ctx atg_eval_ctx_t;

typedef uint64_t atg_subgraph_id_t;
typedef uint64_t atg_attr_id_t;
typedef uint64_t atg_weak_attr_id_t;
typedef uint64_t atg_type_id_t;
typedef uint64_t atg_unique_id_t;

#define ATG_SUBGRAPH_NIL  ((atg_subgraph_id_t)0u)
#define ATG_ATTR_NIL      ((atg_attr_id_t)0u)
#define ATG_WEAK_ATTR_NIL ((atg_weak_attr_id_t)0u)
#define ATG_TYPE_NIL      ((atg_type_id_t)0u)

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

/* =========================================================================
 * Block 2 Functions (ABI 1.1): Indirect, Offset, Weak, Contexts, Observers,
 * Deferral, Flags, Counters, and Subgraph DAG Queries
 * ========================================================================= */

typedef void (*atg_callback_fn)(void* user_ctx);
typedef void (*atg_attr_callback_fn)(atg_attr_id_t attr, void* user_ctx);

typedef enum atg_counter_query_t {
    ATG_COUNTER_NODES = 0,
    ATG_COUNTER_TRANSACTIONS = 1,
    ATG_COUNTER_UPDATES = 2,
    ATG_COUNTER_CHANGES = 3,
    ATG_COUNTER_CONTEXT_ID = 4,
    ATG_COUNTER_GRAPH_ID = 5,
    ATG_COUNTER_CONTEXT_THREAD_UPDATING = 6,
    ATG_COUNTER_THREAD_UPDATING = 7,
    ATG_COUNTER_CONTEXT_NEEDS_UPDATE = 8,
    ATG_COUNTER_SUBGRAPHS = 9,
    ATG_COUNTER_CREATED_SUBGRAPHS = 10,
    ATG_COUNTER_MAIN_THREAD_UPDATES = 11,
    ATG_COUNTER_CREATED_NODES = 12,
    ATG_COUNTER_NEEDS_UPDATE = 13,
    ATG_COUNTER_EDGES = 14,
    ATG_COUNTER_INVALIDATIONS = 15
} atg_counter_query_t;

/* Indirect attributes & field offsets. */
atg_status_t atg_attr_create_indirect(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    size_t logical_size,
    atg_attr_id_t* out_attr);

atg_status_t atg_indirect_get_source(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_source);
atg_status_t atg_indirect_set_source(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t new_source);
atg_status_t atg_indirect_reset_source(atg_graph_t* graph, atg_attr_id_t indirect);
atg_status_t atg_indirect_get_dependency(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_dep);
atg_status_t atg_indirect_set_dependency(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t dep);

atg_status_t atg_attr_create_offset(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    atg_type_id_t field_type,
    size_t byte_offset,
    atg_compare_mode_t compare_mode,
    atg_attr_id_t* out_attr);

/* Weak attributes. */
atg_status_t atg_weak_create(const atg_graph_t* graph, atg_attr_id_t attr, atg_weak_attr_id_t* out_weak);
atg_status_t atg_weak_resolve(const atg_graph_t* graph, atg_weak_attr_id_t weak, atg_attr_id_t* out_attr);
atg_status_t atg_weak_get_value(
    atg_graph_t* graph,
    atg_weak_attr_id_t weak,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value);

/* Shared contexts & callbacks (caller owns atg_context_t* and releases it via atg_context_destroy). */
atg_status_t atg_context_create_shared(atg_graph_t* graph, atg_context_t** out_ctx);
void atg_context_destroy(atg_context_t* ctx);
atg_status_t atg_context_invalidate(atg_context_t* ctx);
atg_status_t atg_context_create_subgraph(atg_context_t* ctx, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph);
atg_status_t atg_context_set_update_callback(
    atg_context_t* ctx, atg_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx);
atg_status_t atg_context_set_invalidation_callback(
    atg_context_t* ctx, atg_attr_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx);
atg_status_t atg_context_set_needs_update(atg_context_t* ctx);
atg_status_t atg_graph_set_needs_update(atg_graph_t* graph);
atg_status_t atg_graph_get_counter(const atg_graph_t* graph, atg_counter_query_t query, uint64_t* out_value);
atg_status_t atg_context_get_counter(const atg_context_t* ctx, atg_counter_query_t query, uint64_t* out_value);

/* Subgraph observers, deferred invalidation, DAG queries & flag updates. */
atg_status_t atg_subgraph_add_observer(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_callback_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_unique_id_t* out_token);
atg_status_t atg_subgraph_remove_observer(atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_unique_id_t token);
atg_status_t atg_graph_begin_deferring_invalidation(atg_graph_t* graph, bool* out_was_deferring);
atg_status_t atg_graph_end_deferring_invalidation(atg_graph_t* graph, bool was_deferring);

atg_status_t atg_subgraph_is_ancestor(
    const atg_graph_t* graph, atg_subgraph_id_t ancestor, atg_subgraph_id_t descendant, bool* out_result);
atg_status_t atg_subgraph_parent_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count);
atg_status_t atg_subgraph_get_parent(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_parent);
atg_status_t atg_subgraph_child_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count);
atg_status_t atg_subgraph_get_child(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_child, uint8_t* out_tag);
atg_status_t atg_subgraph_intersects(const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result);
atg_status_t atg_subgraph_is_dirty(const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result);
atg_status_t atg_subgraph_update(atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags);

/* Attribute flags, state, invalidation & validation. */
atg_status_t atg_attr_get_flags(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_flags);
atg_status_t atg_attr_set_flags(atg_graph_t* graph, atg_attr_id_t attr, uint8_t flags);
atg_status_t atg_attr_has_value(const atg_graph_t* graph, atg_attr_id_t attr, bool* out_has_value);
atg_status_t atg_attr_get_value_state(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_state);
atg_status_t atg_attr_invalidate_value(atg_graph_t* graph, atg_attr_id_t attr);
atg_status_t atg_graph_invalidate_all_values(atg_graph_t* graph);
atg_status_t atg_attr_validate(const atg_graph_t* graph, atg_attr_id_t attr);

/* =========================================================================
 * Block 3 Functions (ABI 1.2): Owned Strings, Tracing, Profiling, Tree,
 * Description/Search/ArchiveJSON, and TCP DebugServer
 * ========================================================================= */

typedef uint64_t atg_tree_elem_id_t;
typedef uint32_t atg_named_event_id_t;
typedef uint32_t atg_trace_mask_t;

#define ATG_TRACE_MASK_ALL (~(atg_trace_mask_t)0u)

/* Heap-allocated UTF-8 string owned by the caller; release via atg_string_free. */
typedef struct atg_string_t {
    char* data;
    size_t len;
} atg_string_t;

void atg_string_free(atg_string_t str);

/* Tracing. */
typedef enum atg_trace_event_kind_t {
    ATG_TRACE_BEGIN_UPDATE = 0,
    ATG_TRACE_END_UPDATE = 1,
    ATG_TRACE_UPDATE_ATTRIBUTE = 2,
    ATG_TRACE_SET_VALUE = 3,
    ATG_TRACE_MARK_DIRTY = 4,
    ATG_TRACE_ADD_EDGE = 5,
    ATG_TRACE_REMOVE_EDGE = 6,
    ATG_TRACE_SET_SOURCE = 7,
    ATG_TRACE_SET_DEPENDENCY = 8,
    ATG_TRACE_MUTATE_BODY = 9,
    ATG_TRACE_CREATE_SUBGRAPH = 10,
    ATG_TRACE_INVALIDATE_SUBGRAPH = 11,
    ATG_TRACE_ADD_CHILD = 12,
    ATG_TRACE_REMOVE_CHILD = 13,
    ATG_TRACE_SET_NEEDS_UPDATE = 14,
    ATG_TRACE_SET_DEADLINE = 15,
    ATG_TRACE_PASSED_DEADLINE = 16,
    ATG_TRACE_NAMED_EVENT = 17,
    ATG_TRACE_BEGIN_UPDATE_ATTRIBUTE = 18,
    ATG_TRACE_BEGIN_UPDATE_SUBGRAPH = 19
} atg_trace_event_kind_t;

typedef struct atg_trace_event_t {
    uint64_t timestamp_ns;
    atg_trace_event_kind_t kind;
    uint64_t graph_id;
    uint64_t primary;
    uint64_t secondary;
    bool changed;
    const char* name; /* Borrowed UTF-8 string valid only during the callback. */
} atg_trace_event_t;

typedef void (*atg_trace_cb_fn)(const atg_trace_event_t* event, void* user_ctx);

atg_status_t atg_trace_add(
    atg_graph_t* graph,
    atg_trace_cb_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_trace_mask_t mask,
    atg_unique_id_t* out_token);
atg_status_t atg_trace_remove(atg_graph_t* graph, atg_unique_id_t token);
atg_status_t atg_trace_prepare(atg_graph_t* graph, atg_unique_id_t token);
atg_status_t atg_trace_register_named_event(
    const char* subsystem, const char* name, atg_named_event_id_t* out_event_id);
atg_status_t atg_trace_record_named_event(
    atg_graph_t* graph, atg_named_event_id_t event_id, uint64_t subject);
atg_status_t atg_trace_record_custom_event(
    atg_graph_t* graph, const char* name, uint64_t subject);

/* Profiling. */
atg_status_t atg_profile_start(atg_graph_t* graph);
atg_status_t atg_profile_stop(atg_graph_t* graph);
atg_status_t atg_profile_is_enabled(const atg_graph_t* graph, bool* out_enabled);
atg_status_t atg_profile_reset(atg_graph_t* graph);
void atg_profile_start_global(void);
void atg_profile_stop_global(void);
bool atg_profile_is_global_enabled(void);
void atg_profile_reset_global(void);
atg_status_t atg_profile_mark(atg_graph_t* graph, const char* label);
atg_status_t atg_profile_get_counts(const atg_graph_t* graph, size_t* out_attr_count, size_t* out_mark_count);

/* Subgraph tree recording. */
atg_status_t atg_graph_set_should_record_tree(atg_graph_t* graph, bool enabled);
atg_status_t atg_graph_should_record_tree(const atg_graph_t* graph, bool* out_enabled);
atg_status_t atg_tree_begin_element(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t value_attr,
    const char* type_name,
    uint32_t flags,
    atg_tree_elem_id_t* out_elem);
atg_status_t atg_tree_end_element(atg_graph_t* graph, atg_subgraph_id_t subgraph);
atg_status_t atg_tree_add_value(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const char* key,
    atg_attr_id_t attr,
    const char* type_name,
    uint32_t flags);
atg_status_t atg_tree_get_root(const atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_tree_elem_id_t* out_elem);

/* Description, search & JSON archive. */
typedef enum atg_description_format_t {
    ATG_DESC_TEXT = 0,
    ATG_DESC_DOT = 1,
    ATG_DESC_JSON = 2
} atg_description_format_t;

atg_status_t atg_graph_copy_description(
    const atg_graph_t* graph, atg_description_format_t format, atg_string_t* out_str);
atg_status_t atg_graph_archive_json(const atg_graph_t* graph, const char* path);
atg_status_t atg_graph_search(
    const atg_graph_t* graph,
    atg_subgraph_id_t subgraph_filter,
    uint8_t flags_mask,
    bool only_dirty,
    bool only_with_value,
    atg_attr_id_t* out_attrs,
    size_t capacity,
    size_t* out_total_count);

/* Cross-platform TCP DebugServer. */
typedef enum atg_debug_server_mode_t {
    ATG_DEBUG_SERVER_NONE = 0,
    ATG_DEBUG_SERVER_LOCAL = 1,
    ATG_DEBUG_SERVER_NETWORK = 2
} atg_debug_server_mode_t;

atg_status_t atg_debug_server_start(atg_debug_server_mode_t mode, uint16_t port, bool* out_started);
void atg_debug_server_stop(void);
bool atg_debug_server_is_running(void);
uint16_t atg_debug_server_port(void);
atg_status_t atg_debug_server_copy_url(atg_string_t* out_url);
atg_status_t atg_debug_server_poll(uint32_t timeout_ms, size_t* out_handled);

/* =========================================================================
 * Block 4 Functions (ABI 1.3): Cooperative Cancellation & Cached Attributes
 * ========================================================================= */

atg_status_t atg_eval_cancel_update(atg_eval_ctx_t* ctx);
atg_status_t atg_eval_was_cancelled(const atg_eval_ctx_t* ctx, bool* out_cancelled);

atg_status_t atg_attr_read_cached(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

atg_status_t atg_attr_read_cached_if_exists(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    atg_type_id_t value_type,
    atg_attr_id_t* out_attr);

#ifdef __cplusplus
}
#endif

#endif /* ATOMICGRAPH_ATG_C_H */
