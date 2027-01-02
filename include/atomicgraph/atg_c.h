// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c.h
//  Created by erhusoft on 2026-12-13.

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
#define ATG_ABI_VERSION_MINOR 14u

/// Writes the supported C ABI major and minor versions.
/// - Parameter out_major: Receives the ABI major version.
/// - Parameter out_minor: Receives the ABI minor version.
void atg_abi_version(uint32_t* out_major, uint32_t* out_minor);

/* =========================================================================
 * Opaque Handles & Identifiers
 * ========================================================================= */

/// Opaque graph handle; release it with `atg_graph_destroy`.
typedef struct atg_graph atg_graph_t;
/// Opaque shared context handle; release it with `atg_context_destroy`.
typedef struct atg_context atg_context_t;
/// Borrowed rule evaluation context valid only during its callback.
typedef struct atg_eval_ctx atg_eval_ctx_t;
/// Opaque part in holding a subgraph; give it up with `atg_subgraph_release`.
typedef struct atg_subgraph_ref atg_subgraph_ref_t;

/// Identifier of a subgraph within a graph.
typedef uint64_t atg_subgraph_id_t;
/// Identifier of an attribute within a graph.
typedef uint64_t atg_attr_id_t;
/// Identifier of a weak attribute reference.
typedef uint64_t atg_weak_attr_id_t;
/// Identifier of a registered value type.
typedef uint64_t atg_type_id_t;
/// Token identifying an observer or trace registration.
typedef uint64_t atg_unique_id_t;

#define ATG_SUBGRAPH_NIL  ((atg_subgraph_id_t)0u)
#define ATG_ATTR_NIL      ((atg_attr_id_t)0u)
#define ATG_WEAK_ATTR_NIL ((atg_weak_attr_id_t)0u)
#define ATG_TYPE_NIL      ((atg_type_id_t)0u)

/* =========================================================================
 * Status Codes (no C++ exceptions cross the ABI boundary)
 *
 *  - ATG_OK:                      Success.
 *  - ATG_ERR_INVALID_ARG:         Invalid argument, pointer, or alignment.
 *  - ATG_ERR_INVALID_HANDLE:      Handle is nil, stale, or belongs to another graph.
 *  - ATG_ERR_GRAPH_INVALIDATED:   Operation attempted on an invalidated graph.
 *  - ATG_ERR_TYPE_MISMATCH:       Value does not match the registered type.
 *  - ATG_ERR_CYCLE:               Attribute that reads itself, or a cycle without any value to go on with.
 *  - ATG_ERR_NO_VALUE:            Read attempted before a value was initialized.
 *  - ATG_ERR_WRITE_DURING_UPDATE: Input with active readers was written during update.
 *  - ATG_ERR_OUT_OF_RANGE:        Index is outside the valid range.
 *  - ATG_ERR_INTERNAL:            Unexpected internal invariant violation.
 * ========================================================================= */

/// Status code returned by C ABI operations; no C++ exception crosses the ABI.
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
/// Returns the last error message for the calling thread.
/// The returned pointer is borrowed and remains valid until the next error on this thread.
/// - Returns: A borrowed thread-local UTF-8 message.
const char* atg_last_error_message(void);

/* =========================================================================
 * Comparison modes used by the registered type descriptor callbacks.
 * ========================================================================= */

/// Policy for comparing values and cutting propagation after equal writes.
typedef enum atg_compare_mode_t {
    ATG_COMPARE_BITWISE = 0,
    ATG_COMPARE_INDIRECT = 1,
    ATG_COMPARE_EQUATABLE_UNLESS_POD = 2,
    ATG_COMPARE_EQUATABLE_ALWAYS = 3,
    /// Only for an offset (ABI 1.9): in the mode of the value it is a part of, and as that part of the value.
    ATG_COMPARE_AS_WHOLE = 4
} atg_compare_mode_t;

/* =========================================================================
 * Type Descriptors
 * ========================================================================= */

/// Flags describing how a registered type stores and compares values.
enum {
    ATG_TYPE_FLAG_NONE = 0u,
    ATG_TYPE_FLAG_POD  = 1u << 0,
    /// The type's comparison layout is not ready yet: values compare by bytes until `atg_type_set_ready`.
    ATG_TYPE_FLAG_LAYOUT_PENDING = 1u << 1,
    /// The first comparison of the type in each comparison mode is bytewise; the later ones apply that mode.
    ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE = 1u << 2
};

/// Callback that constructs one value in uninitialized destination storage.
/// - Parameter dst: Destination storage aligned for the registered type.
/// - Parameter src: The live source value to copy.
/// - Parameter type_ctx: The context supplied by the type descriptor.
typedef void (*atg_copy_init_fn)(void* dst, const void* src, void* type_ctx);
/// Callback that constructs one value in uninitialized destination storage out of another one, which it ends.
/// - Parameter dst: Destination storage aligned for the registered type.
/// - Parameter src: The live source value; its storage holds nothing afterwards.
/// - Parameter type_ctx: The context supplied by the type descriptor.
typedef void (*atg_move_init_fn)(void* dst, void* src, void* type_ctx);
/// Callback that destroys one live value in place.
/// - Parameter ptr: The live value to destroy, without freeing its storage.
/// - Parameter type_ctx: The context supplied by the type descriptor.
typedef void (*atg_destroy_value_fn)(void* ptr, void* type_ctx);
/// Callback that tests language-level equality of two live values.
/// - Parameter lhs: The first value.
/// - Parameter rhs: The second value.
/// - Parameter type_ctx: The context supplied by the type descriptor.
/// - Returns: Whether the values compare equal.
typedef bool (*atg_equal_fn)(const void* lhs, const void* rhs, void* type_ctx);
/// Callback that tests whether two live values are as good as each other in one comparison mode.
/// - Parameter lhs: The first value.
/// - Parameter rhs: The second value.
/// - Parameter mode: The mode of the attribute that has the values.
/// - Parameter type_ctx: The context supplied by the type descriptor.
/// - Returns: Whether the values compare equal.
typedef bool (*atg_equal_in_mode_fn)(const void* lhs, const void* rhs, atg_compare_mode_t mode, void* type_ctx);
/// Callback that tests whether the same bytes of two live values are as good as each other in one comparison mode.
///
/// It is asked only after the whole values, which are not.
/// - Parameter lhs: The first value.
/// - Parameter rhs: The second value.
/// - Parameter offset: Where the bytes start in both.
/// - Parameter size: How many bytes count.
/// - Parameter mode: The mode of the attribute that has the values.
/// - Parameter type_ctx: The context supplied by the type descriptor.
/// - Returns: Whether the parts compare equal.
typedef bool (*atg_equal_in_range_fn)(
    const void* lhs, const void* rhs, size_t offset, size_t size, atg_compare_mode_t mode, void* type_ctx);
/// Callback that releases a retained callback or type context.
/// - Parameter ctx: The context to release exactly once.
typedef void (*atg_destroy_ctx_fn)(void* ctx);

/// Value layout and lifetime callbacks copied during type registration.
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
    atg_move_init_fn move_init;       /* Optional; NULL copies and destroys instead. */
    atg_equal_in_mode_fn equal_in_mode; /* Optional (ABI 1.7); decides in every mode. */
    atg_equal_in_range_fn equal_in_range; /* Optional (ABI 1.9); NULL compares a part as a value of its own type. */
} atg_type_desc_t;

/* =========================================================================
 * Rule & ResumableRule Descriptors
 * ========================================================================= */

/// Callback that evaluates a rule and sets its output through the borrowed context.
/// - Parameter ctx: The evaluation context, valid only for this callback.
/// - Parameter rule_ctx: The context retained by the graph for this rule.
typedef void (*atg_rule_eval_fn)(atg_eval_ctx_t* ctx, void* rule_ctx);

/// Callback that gives a value to an attribute that needs itself before its rule has given any.
///
/// It is called only in a cycle, or when the update is cancelled before the first run of the rule. Without it, or if it
/// gives nothing, the rule runs: in a cycle, again inside its own run.
/// - Parameter rule_ctx: The context retained by the graph for this rule.
/// - Parameter out_value: Receives the initialized value, which the graph then owns.
/// - Returns: Whether it gave a value.
typedef bool (*atg_rule_initial_value_fn)(void* rule_ctx, void* out_value);

/// In which threads a rule can run (ABI 1.10). It matters to `atg_graph_with_main_thread_handler`.
typedef enum atg_rule_threads_t {
    /// It needs the main thread, and its value may have references to what is only for it.
    ATG_RULE_MAIN_THREAD = 0,
    /// It can run in any thread.
    ATG_RULE_ANY_THREAD = 1 << 0,
    /// Its value is as good in any thread, whatever it is made of.
    ATG_RULE_ASYNC = 1 << 1
} atg_rule_threads_t;

/// State bits of an attribute, as `atg_attr_get_value_state` gives them. An indirect attribute or an offset has those of
/// what it shows.
typedef enum atg_value_state_t {
    /// A source changed, and the value may be out of date.
    ATG_VALUE_STATE_DIRTY = 1 << 0,
    /// The rule has to run, whether its inputs changed or not.
    ATG_VALUE_STATE_PENDING = 1 << 1,
    /// It is being brought up to date (ABI 1.10).
    ATG_VALUE_STATE_UPDATING = 1 << 2,
    /// There is a value.
    ATG_VALUE_STATE_VALUE_EXISTS = 1 << 3,
    /// The rule needs the main thread, or it is out of date because of one that does.
    ATG_VALUE_STATE_MAIN_THREAD = 1 << 4,
    /// The value may have references to what is only for the main thread.
    ATG_VALUE_STATE_MAIN_REF = 1 << 5,
    /// The rule needs the main thread.
    ATG_VALUE_STATE_REQUIRES_MAIN_THREAD = 1 << 6,
    /// The rule was invalidated by hand, or its body changed, and it has not run since.
    ATG_VALUE_STATE_SELF_MODIFIED = 1 << 7
} atg_value_state_t;

/// Descriptor for a lazy rule; the graph owns `rule_ctx` after creation.
typedef struct atg_rule_desc_t {
    uint32_t struct_size; /* Must be sizeof(atg_rule_desc_t). */
    atg_type_id_t value_type;
    atg_compare_mode_t compare_mode;
    atg_rule_eval_fn eval;
    void* rule_ctx;                 /* Owned by engine once created. */
    atg_destroy_ctx_fn destroy_ctx; /* Optional destructor for rule_ctx. */
    const void* initial_value;      /* Optional initial value (copied via copy_init). */
    atg_rule_initial_value_fn initial_in_cycle; /* Optional (ABI 1.6). */
    uint32_t threads;               /* Bits of atg_rule_threads_t (ABI 1.10). */
    /// Bytes that the rule itself takes and their alignment, which tell the page that it is in (ABI 1.14).
    /// With an alignment of 0 it is as a closure: 16 bytes aligned to 8.
    uint32_t body_size, body_alignment;
} atg_rule_desc_t;

/// Result kind returned by a resumable rule step.
typedef enum atg_rule_step_kind_t {
    ATG_RULE_STEP_FINISHED = 0,
    ATG_RULE_STEP_NEEDS_INPUT = 1
} atg_rule_step_kind_t;

/// Result of one resumable rule step, including a requested input when needed.
typedef struct atg_rule_step_t {
    atg_rule_step_kind_t kind;
    atg_attr_id_t input;
} atg_rule_step_t;

/// Callback that advances a resumable rule by one step.
/// - Parameter ctx: The evaluation context, valid only for this callback.
/// - Parameter rule_ctx: The context retained by the graph for this rule.
/// - Returns: A finished step or the next required input.
typedef atg_rule_step_t (*atg_resumable_rule_fn)(atg_eval_ctx_t* ctx, void* rule_ctx);

/// Descriptor for a resumable rule; the graph owns `rule_ctx` after creation.
typedef struct atg_resumable_rule_desc_t {
    uint32_t struct_size; /* Must be sizeof(atg_resumable_rule_desc_t). */
    atg_type_id_t value_type;
    atg_compare_mode_t compare_mode;
    atg_resumable_rule_fn resume;
    void* rule_ctx;                 /* Owned by engine once created. */
    atg_destroy_ctx_fn destroy_ctx; /* Optional destructor for rule_ctx. */
    const void* initial_value;      /* Optional initial value (copied via copy_init). */
    atg_rule_initial_value_fn initial_in_cycle; /* Optional (ABI 1.6). */
    uint32_t threads;               /* Bits of atg_rule_threads_t (ABI 1.10). */
} atg_resumable_rule_desc_t;

/* =========================================================================
 * Block 1 Functions
 * ========================================================================= */

/* Graph lifecycle (caller owns atg_graph_t* and releases it via atg_graph_destroy). */
/// Creates an empty graph and transfers its handle to the caller.
/// - Parameter out_graph: Receives the caller-owned graph handle.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_create(atg_graph_t** out_graph);
/// Destroys a graph and all of its owned nodes, subgraphs, and contexts, after calling those that observe its subgraphs
/// if it has not been invalidated.
/// The handle must not be used after this call.
/// - Parameter graph: The graph used by this operation.
void atg_graph_destroy(atg_graph_t* graph);
/// Invalidates a graph so its existing handles can no longer be used.
/// Its subgraphs end one after another: those that observe one are called and its values are released before the next one
/// ends, so the others are still valid for them.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_invalidate(atg_graph_t* graph);
/// Gets the permanent root subgraph of a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_root: Receives the root subgraph identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_root_subgraph(const atg_graph_t* graph, atg_subgraph_id_t* out_root);

/* Type registration. */
/// Registers a value layout and its copy, destruction, and equality callbacks.
/// On success, the graph owns `type_ctx` and calls `destroy_ctx` when the type is released.
/// - Parameter graph: The graph used by this operation.
/// - Parameter desc: The descriptor defining the value or rule.
/// - Parameter out_type: Receives the registered type identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_type_register(atg_graph_t* graph, const atg_type_desc_t* desc, atg_type_id_t* out_type);

/// Marks a type whose comparison layout is now ready, so its own equality applies from the next comparison.
/// A type registered with `ATG_TYPE_FLAG_LAYOUT_PENDING` compares by bytes (whatever its mode) until this call.
/// - Parameter graph: The graph used by this operation.
/// - Parameter type: The registered type identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_type_set_ready(atg_graph_t* graph, atg_type_id_t type);

/* Subgraphs. */
/// Creates a child subgraph in the given graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter parent: The parent subgraph identifier.
/// - Parameter out_subgraph: Receives the new subgraph identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_create(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph);
/// Invalidates a subgraph and the attributes it owns.
/// All those that observe it, or a subgraph under it, are called before any value is released, and the values go from the
/// last one that was made to the first one, those with flags of each page before the others.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_invalidate(atg_graph_t* graph, atg_subgraph_id_t subgraph);
/// Holds a subgraph (ABI 1.13). When the last of those who hold it lets it go, it ends as with `atg_subgraph_invalidate`,
/// whether it has parents or not. One that nobody has ever held goes on until it is invalidated.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation. The root goes on with its graph all the same.
/// - Parameter out_ref: Receives what to give to `atg_subgraph_release`, once.
/// - Returns: `ATG_OK` on success, or `ATG_ERR_INVALID_HANDLE` if the subgraph has ended or is ending because nobody held it.
atg_status_t atg_subgraph_retain(atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_subgraph_ref_t** out_ref);
/// Holds a subgraph no more (ABI 1.13). It can be called after the subgraph has ended, and after its graph is destroyed.
/// The last one has to be let go where the graph is used, and any other from whatever thread.
/// - Parameter ref: What `atg_subgraph_retain` gave.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_release(atg_subgraph_ref_t* ref);
/// Checks whether a subgraph is still valid. It stops being so as soon as its invalidation is requested, even when an
/// update or a deferral makes the teardown wait; its descendants remain valid until then.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter out_valid: Receives whether the handle is valid.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_is_valid(const atg_graph_t* graph, atg_subgraph_id_t subgraph, bool* out_valid);
/// Gives the identifier of the context through which a subgraph was made, which is `ATG_COUNTER_CONTEXT_ID` of that context.
/// With it and `atg_attr_get_owner_subgraph`, an attribute tells of which of the graphs that share their storage it is.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter out_context_id: Receives the identifier of the context.
/// - Returns: `ATG_OK` on success, or an error status, also if the subgraph has ended.
atg_status_t atg_subgraph_get_context_id(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint64_t* out_context_id);
/// Adds a tagged child edge between subgraphs.
///
/// Subgraphs can have each other, or themselves (since ABI 1.11). One that is ending can still have new ties, which go
/// with it. Nothing is done with a child that has ended. It is an error for the child to be the root, or to be already a
/// child of that parent.
/// - Parameter graph: The graph used by this operation.
/// - Parameter parent: The parent subgraph identifier.
/// - Parameter child: The child subgraph identifier.
/// - Parameter tag: The edge tag.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_add_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child, uint8_t tag);
/// Removes a child edge between subgraphs.
/// - Parameter graph: The graph used by this operation.
/// - Parameter parent: The parent subgraph identifier.
/// - Parameter child: The child subgraph identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_remove_child(atg_graph_t* graph, atg_subgraph_id_t parent, atg_subgraph_id_t child);

/* Attributes: input, rule, resumable rule. */
/// Creates a mutable input attribute with a copied initial value.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter value_type: The registered value type.
/// - Parameter compare_mode: The policy for comparing old and new values.
/// - Parameter initial_value: The initial value, copied into graph-owned storage.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_create_input(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_type_id_t value_type,
    atg_compare_mode_t compare_mode,
    const void* initial_value,
    atg_attr_id_t* out_attr);

/// Creates a lazily evaluated rule attribute.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter desc: The descriptor defining the value or rule.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_create_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

/// Creates a rule that can yield while waiting for an input.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter desc: The descriptor defining the value or rule.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_create_resumable_rule(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const atg_resumable_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

/* External read & write.
 * atg_attr_get_value copies the value into uninitialized caller memory `out_value`
 * via the type's copy_init; the caller owns `out_value` and must destroy it. */
/// Evaluates and copies an attribute value into caller-owned storage.
/// The caller owns the copied value and must invoke its registered destructor when needed.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_get_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value);

/// Reads `input` for `reader`, which depends on it from then on. It is for what an attribute hands out to be used
/// later, when it is not its rule that runs: if `input` changes, `reader` gets out of date. The rule that is running, if
/// any, does not depend on `input`. A dependency that the rule of `reader` does not read itself lasts until it has run once
/// more.
/// - Parameter graph: The graph used by this operation.
/// - Parameter reader: The direct attribute that depends on `input`.
/// - Parameter input: The attribute to read.
/// - Parameter expected_type: The expected registered value type of `input`.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
/// - Parameter out_changed: Receives whether `input` changed since the rule of `reader` last ran. It may be null.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_get_input_value(
    atg_graph_t* graph,
    atg_attr_id_t reader,
    atg_attr_id_t input,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_changed);

/// Writes a new input value and applies its equality policy.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter new_value: The new value, copied into graph-owned storage.
/// - Parameter out_changed: Receives whether the stored value changed.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_set_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void* new_value,
    bool* out_changed);

/* Evaluation context operations (valid only inside rule/resumable callbacks). */
/// Reads an attribute while recording a rule dependency.
/// The copied result belongs to the caller and must be destroyed when needed.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_read(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value);

/// Reads an attribute like `atg_eval_read`, but the rule does not bring it up to date before it runs: it is brought up to
/// date when it is read, and the rule runs again whenever it was invalidated, even if its value ends up the same.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_read_unprefetched(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value);

/// Polls a dependency during resumable rule evaluation.
/// Destroy the copied value only when `out_ready` is true.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
/// - Parameter out_ready: Receives whether a polled value was written to `out_value`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_poll(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_ready);

/// Copies a rule output into the current evaluation. It is the value of the attribute from then on.
///
/// A rule may give several. Each one is compared with the one there is, which stays if they are equal; otherwise who reads
/// the attribute has to run, also if the rule goes back later to the value it had.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter value: The value to copy as the current output.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_set_output(
    atg_eval_ctx_t* ctx,
    const void* value);

/// Moves a rule output into the current evaluation, as `atg_eval_set_output` copies it.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter value: The value to take; when this succeeds its storage holds nothing, and must not be destroyed.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_move_output(
    atg_eval_ctx_t* ctx,
    void* value);

/// Copies the value of the attribute, if the current evaluation has already given one.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage; it is populated only when `out_has_value` is true.
/// - Parameter out_has_value: Receives whether the rule has given an output in this evaluation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_get_output(
    atg_eval_ctx_t* ctx,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value);

/// Reads an attribute like `atg_eval_read`, without copying its value.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter attr: The attribute identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Receives the address of the stored value, valid until the graph is used again.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_borrow(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void** out_value);

/// Gets the attribute currently being evaluated in `ctx`.
/// - Parameter ctx: The evaluation context, valid only during its callback.
/// - Parameter out_attr: Receives the evaluating attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_self(const atg_eval_ctx_t* ctx, atg_attr_id_t* out_attr);
/// Reads a dependency like `atg_eval_read` and reports whether it changed since this rule last ran.
/// A dependency read for the first time counts as changed.
/// - Parameter ctx: The active evaluation context.
/// - Parameter attr: The dependency attribute identifier.
/// - Parameter expected_type: The registered type of the dependency.
/// - Parameter out_value: Receives a copy of the value.
/// - Parameter out_changed: Receives whether the dependency changed.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_read_changed(
    atg_eval_ctx_t* ctx,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_changed);
/// Checks whether any recorded input of the evaluating rule changed, leaving out the excluded ones.
/// - Parameter ctx: The active evaluation context.
/// - Parameter excluded: Attributes to leave out; may be null when `excluded_count` is zero.
/// - Parameter excluded_count: The number of excluded attributes.
/// - Parameter out_changed: Receives whether another input changed.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_any_inputs_changed(
    atg_eval_ctx_t* ctx,
    const atg_attr_id_t* excluded,
    size_t excluded_count,
    bool* out_changed);
/// Copies the stored value of the currently evaluating attribute without recording a dependency: the last one that its rule
/// has given in this evaluation, or else the one from before.
/// Destroy the copied value only when `out_has_value` is true.
/// - Parameter ctx: The evaluation context, valid only during its callback.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value.
/// - Parameter out_has_value: Receives whether a value was stored.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_get_previous(
    const atg_eval_ctx_t* ctx,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value);

/* =========================================================================
 * Block 2 Functions (ABI 1.1): Indirect, Offset, Weak, Contexts, Observers,
 * Deferral, Flags, Counters, and Subgraph DAG Queries
 * ========================================================================= */

/// Callback receiving a caller-provided context pointer.
/// - Parameter user_ctx: The state supplied during callback registration.
typedef void (*atg_callback_fn)(void* user_ctx);
/// Callback receiving an attribute identifier and caller context.
/// - Parameter attr: The attribute associated with the event.
/// - Parameter user_ctx: The state supplied during callback registration.
typedef void (*atg_attr_callback_fn)(atg_attr_id_t attr, void* user_ctx);

/// Diagnostic counters available for graph and context queries.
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
    ATG_COUNTER_MAIN_THREAD_UPDATES = 11, /* Reads that needed the main thread, and requests to its handler. */
    ATG_COUNTER_CREATED_NODES = 12,
    ATG_COUNTER_NEEDS_UPDATE = 13,
    ATG_COUNTER_EDGES = 14,
    ATG_COUNTER_INVALIDATIONS = 15
} atg_counter_query_t;

/* Indirect attributes & field offsets. */
/// Creates an attribute that forwards reads to another attribute.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter source: The source attribute identifier.
/// - Parameter logical_size: The logical size of the indirect value in bytes.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_create_indirect(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    size_t logical_size,
    atg_attr_id_t* out_attr);

/// Gets the current source of an indirect attribute. If it was given an offset, that is the attribute with the whole value,
/// which may be of another type.
/// - Parameter graph: The graph used by this operation.
/// - Parameter indirect: The indirect attribute identifier.
/// - Parameter out_source: Receives the current source identifier, or zero if it follows nothing.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_indirect_get_source(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_source);
/// Redirects an indirect attribute to a new source.
///
/// Given an offset, it follows that part of the value also once the offset is gone. If what it follows goes, it goes back to
/// its first source, and to nothing if that one is gone too: reading it is an error then, and rules that had read it keep
/// their value.
/// - Parameter graph: The graph used by this operation.
/// - Parameter indirect: The indirect attribute identifier.
/// - Parameter new_source: The new source attribute identifier, or zero to go back to the first one.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_indirect_set_source(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t new_source);
/// Makes an indirect attribute follow its first source again, or nothing if it is gone. Who reads it runs again.
/// - Parameter graph: The graph used by this operation.
/// - Parameter indirect: The indirect attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_indirect_reset_source(atg_graph_t* graph, atg_attr_id_t indirect);
/// Gets the optional extra dependency of an indirect attribute.
/// - Parameter graph: The graph used by this operation.
/// - Parameter indirect: The indirect attribute identifier.
/// - Parameter out_dep: Receives the optional dependency identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_indirect_get_dependency(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_dep);
/// Sets or clears an indirect attribute's extra dependency.
/// - Parameter graph: The graph used by this operation.
/// - Parameter indirect: The indirect attribute identifier.
/// - Parameter dep: The dependency identifier, or zero to clear it.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_indirect_set_dependency(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t dep);

/// Creates a typed projection into a source value at a byte offset.
///
/// It shows the part where it is, and keeps nothing: what the source lets go of does not live on for it. All of the value
/// of an offset or of an indirect, compared as the whole, is that attribute itself.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter source: The source attribute identifier.
/// - Parameter field_type: The registered type of the projected field, which may hold references.
/// - Parameter byte_offset: The byte offset of the field within the source value.
/// - Parameter compare_mode: How the old and the new part are compared: as values of the field type in a mode, or as the
///   source compares that part of its own value (`ATG_COMPARE_AS_WHOLE`).
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_create_offset(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    atg_type_id_t field_type,
    size_t byte_offset,
    atg_compare_mode_t compare_mode,
    atg_attr_id_t* out_attr);

/* Weak attributes. */
/// Creates a weak handle that does not retain an attribute's subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter out_weak: Receives the weak handle identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_weak_create(const atg_graph_t* graph, atg_attr_id_t attr, atg_weak_attr_id_t* out_weak);
/// Resolves a weak handle to a live attribute identifier.
/// - Parameter graph: The graph used by this operation.
/// - Parameter weak: The weak handle identifier.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_weak_resolve(const atg_graph_t* graph, atg_weak_attr_id_t weak, atg_attr_id_t* out_attr);
/// Copies a weak attribute's value when its target remains alive.
/// Destroy the copied value only when `out_has_value` is true.
/// - Parameter graph: The graph used by this operation.
/// - Parameter weak: The weak handle identifier.
/// - Parameter expected_type: The expected registered value type.
/// - Parameter out_value: Uninitialized caller storage for a copied value; destroy it with the type callback when populated.
///   Null only asks whether there is something to read, which runs no rule.
/// - Parameter out_has_value: Receives whether a live value was copied.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_weak_get_value(
    atg_graph_t* graph,
    atg_weak_attr_id_t weak,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value);

/* Shared contexts & callbacks (caller owns atg_context_t* and releases it via atg_context_destroy). */
/// Creates a shared graph context owned by the caller.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_ctx: Receives the caller-owned shared context.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_create_shared(atg_graph_t* graph, atg_context_t** out_ctx);
/// Gives the context that a graph has from the start, which is that of the subgraphs made with `atg_subgraph_create`.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_ctx: Receives a caller-owned handle to the context.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_get_context(atg_graph_t* graph, atg_context_t** out_ctx);
/// Releases a handle to a graph context, which ends if it is a shared one.
/// The context handle must not be used afterward.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
void atg_context_destroy(atg_context_t* ctx);
/// Invalidates a graph context, and with it the subgraphs made through it. With the last context of a graph goes the
/// whole graph.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_invalidate(atg_context_t* ctx);
/// Creates a subgraph associated with a context.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter parent: The parent subgraph identifier.
/// - Parameter out_subgraph: Receives the new subgraph identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_create_subgraph(atg_context_t* ctx, atg_subgraph_id_t parent, atg_subgraph_id_t* out_subgraph);
/// Installs a callback for updates requested by a context.
/// It runs once for each request, when something out of date may be read from outside of any update or a subgraph updates.
/// Subgraphs that it invalidates go later, as in an update.
/// The context owns `user_ctx` after successful registration and releases it through `destroy_ctx`.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter cb: The callback invoked for matching events.
/// - Parameter user_ctx: Caller-provided state retained until the callback registration is removed.
/// - Parameter destroy_ctx: Optional callback that releases `user_ctx` when its registration ends.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_set_update_callback(
    atg_context_t* ctx, atg_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx);
/// Installs a callback for changes that come to a context from another one of the same graph.
/// It is told of the first one, and of no other until something is read from outside of any update.
/// The context owns `user_ctx` after successful registration and releases it through `destroy_ctx`.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter cb: The callback invoked for matching events.
/// - Parameter user_ctx: Caller-provided state retained until the callback registration is removed.
/// - Parameter destroy_ctx: Optional callback that releases `user_ctx` when its registration ends.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_set_invalidation_callback(
    atg_context_t* ctx, atg_attr_callback_fn cb, void* user_ctx, atg_destroy_ctx_fn destroy_ctx);
/// Marks a context as needing an update.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_set_needs_update(atg_context_t* ctx);
/// Marks a graph as needing an update.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_set_needs_update(atg_graph_t* graph);
/// Reads a diagnostic counter from a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter query: The counter to read.
/// - Parameter out_value: Receives the requested counter value.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_get_counter(const atg_graph_t* graph, atg_counter_query_t query, uint64_t* out_value);
/// Reads a diagnostic counter from a context.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter query: The counter to read.
/// - Parameter out_value: Receives the requested counter value.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_context_get_counter(const atg_context_t* ctx, atg_counter_query_t query, uint64_t* out_value);

/* Subgraph observers, deferred invalidation, DAG queries & flag updates. */
/// Registers an observer for subgraph invalidation.
/// The graph owns `user_ctx` after successful registration and releases it through `destroy_ctx`.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter cb: The callback invoked for matching events.
/// - Parameter user_ctx: Caller-provided state retained until the callback registration is removed.
/// - Parameter destroy_ctx: Optional callback that releases `user_ctx` when its registration ends.
/// - Parameter out_token: Receives a token used to remove the registration.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_add_observer(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_callback_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_unique_id_t* out_token);
/// Removes a registered subgraph observer. The last one that was added is called in its place from then on.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter token: The registration token.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_remove_observer(atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_unique_id_t token);
/// Begins a scope that defers physical subgraph invalidation.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_was_deferring: Receives the previous invalidation deferral state.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_begin_deferring_invalidation(atg_graph_t* graph, bool* out_was_deferring);
/// Ends a deferral scope and restores its previous state.
/// - Parameter graph: The graph used by this operation.
/// - Parameter was_deferring: The previous state returned by `atg_graph_begin_deferring_invalidation`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_end_deferring_invalidation(atg_graph_t* graph, bool was_deferring);

/// Checks whether one subgraph is an ancestor of another.
/// - Parameter graph: The graph used by this operation.
/// - Parameter ancestor: The possible ancestor subgraph.
/// - Parameter descendant: The possible descendant subgraph.
/// - Parameter out_result: Receives the Boolean query result.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_is_ancestor(
    const atg_graph_t* graph, atg_subgraph_id_t ancestor, atg_subgraph_id_t descendant, bool* out_result);
/// Counts the parents of a subgraph. One that has ended has none, and the root of the graph does not count.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter out_count: Receives the number of matching elements.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_parent_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count);
/// Gets a parent subgraph by index, out of those that `atg_subgraph_parent_count` counts.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter index: The zero-based element index.
/// - Parameter out_parent: Receives the parent identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_get_parent(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_parent);
/// Counts the children of a subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter out_count: Receives the number of matching elements.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_child_count(const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t* out_count);
/// Gets a child subgraph and its tag by index.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter index: The zero-based element index.
/// - Parameter out_child: Receives the child identifier.
/// - Parameter out_tag: Receives the child edge tag.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_get_child(
    const atg_graph_t* graph, atg_subgraph_id_t subgraph, size_t index, atg_subgraph_id_t* out_child, uint8_t* out_tag);
/// Checks whether a subgraph intersects a flag mask.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter flags: The flags used by this operation.
/// - Parameter out_result: Receives the Boolean query result.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_intersects(const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result);
/// Checks whether a subgraph has dirty work for a flag mask.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter flags: The flags used by this operation.
/// - Parameter out_result: Receives the Boolean query result.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_is_dirty(const atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags, bool* out_result);
/// Evaluates dirty work in a subgraph for selected flags.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter flags: The flags used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_update(atg_graph_t* graph, atg_subgraph_id_t subgraph, uint8_t flags);
/// Iterates over attributes in a subgraph matching `flags`.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter flags: The flag mask to filter attributes.
/// - Parameter cb: Callback invoked for each matching attribute.
/// - Parameter user_ctx: Caller-provided state passed to `cb`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_subgraph_for_each(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint8_t flags,
    atg_attr_callback_fn cb,
    void* user_ctx);

/// Saved active update state returned by `atg_graph_clear_update`.
typedef struct atg_update_token_t {
    bool updating;
    atg_attr_id_t evaluating;
} atg_update_token_t;

/// Suspends the active update state of a graph and returns the previous token.
/// Nothing is recorded as an input meanwhile, and attributes can be read and written as outside of an update. The update
/// has not ended, though: the teardown of invalidated subgraphs and the update callbacks wait for it, and cancelling an
/// update that starts meanwhile cancels it too.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_token: Receives the suspended update token.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_clear_update(atg_graph_t* graph, atg_update_token_t* out_token);
/// Restores a previously suspended update token on a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter token: The token returned by `atg_graph_clear_update`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_set_update(atg_graph_t* graph, atg_update_token_t token);

/// Sets a cooperative deadline in nanoseconds since the steady clock epoch.
/// Pass zero to clear the deadline.
atg_status_t atg_graph_set_deadline(atg_graph_t* graph, int64_t deadline_ns);
/// Gets the deadline in nanoseconds since the steady clock epoch, or zero when cleared.
atg_status_t atg_graph_get_deadline(const atg_graph_t* graph, int64_t* out_ns);
/// Checks whether an active cooperative deadline has passed.
atg_status_t atg_graph_has_deadline_passed(atg_graph_t* graph, bool* out_passed);
/// Cancels the current update if its deadline has passed. Requires an active update, as `atg_graph_cancel_update` does.
atg_status_t atg_graph_cancel_update_if_needed(atg_graph_t* graph);
/// Requests cooperative cancellation of the update under way in the graph, and of those it was started from (ABI 1.11).
///
/// Unlike `atg_eval_cancel_update`, it does not need the context of a rule: it is also for when the update was left aside
/// by `atg_graph_clear_update`, or waits for the handler of the main thread. In an update callback it does nothing.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status, as when there is no update.
atg_status_t atg_graph_cancel_update(atg_graph_t* graph);
/// Checks whether the update under way in the graph was cancelled, be it left aside or not (ABI 1.11).
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_cancelled: Receives whether it was cancelled.
/// - Returns: `ATG_OK` on success, or an error status, as when there is no update.
atg_status_t atg_graph_update_was_cancelled(const atg_graph_t* graph, bool* out_cancelled);
/// Checks whether the current attribute's rule body was modified.
atg_status_t atg_graph_current_was_modified(const atg_graph_t* graph, bool* out_modified);
/// Runs a callback with the active update temporarily suspended, as `atg_graph_clear_update` does.
atg_status_t atg_graph_without_update(atg_graph_t* graph, atg_callback_fn cb, void* user_ctx);

/// Asked when a rule that needs the main thread is about to run. Call `run(run_ctx)` once before returning, in that thread.
/// The continuation and its context are valid only during the handler invocation.
typedef void (*atg_main_thread_handler_fn)(atg_callback_fn run, void* run_ctx, void* user_ctx);
/// Runs `body` with a handler for the rules that need the main thread, as `atg_rule_threads_t` says of each.
/// It is asked once for each read that has to run one of them, and the rest of what that read needs goes on in `run`.
/// Both callbacks receive `user_ctx` and are scoped to this call.
atg_status_t atg_graph_with_main_thread_handler(
    atg_graph_t* graph, atg_main_thread_handler_fn handler, atg_callback_fn body, void* user_ctx);

/// Direction and scope bits for breadth-first traversal.
typedef enum atg_graph_search_options_t {
    ATG_SEARCH_INPUTS = 1u << 0,
    ATG_SEARCH_OUTPUTS = 1u << 1,
    ATG_SEARCH_GRAPH_CONTEXTS = 1u << 2
} atg_graph_search_options_t;
/// Return true to stop the search. The predicate must not mutate the graph or start another search.
typedef bool (*atg_attr_predicate_fn)(atg_attr_id_t attr, void* user_ctx);
/// Visits the attributes with a value of their own that are reached from `start`, breadth-first and `start` the first one.
/// In the place of an offset goes what it is a part of. An indirect takes its turn without being visited: its input is what
/// it follows, and its outputs are who reads it. With zero options only `start` is considered.
atg_status_t atg_graph_breadth_first_search(
    atg_graph_t* graph, atg_attr_id_t start, uint32_t options, atg_attr_predicate_fn cb,
    void* user_ctx, bool* out_found);

/* Attribute flags, state, invalidation & validation. */
/// Gets the owning graph's stable identifier (the same as `ATG_COUNTER_GRAPH_ID`).
atg_status_t atg_attr_get_owner_graph(const atg_graph_t* graph, atg_attr_id_t attr, uint64_t* out_graph_id);
/// Gets the identifier of the subgraph that owns the attribute, or `ATG_SUBGRAPH_NIL` while that one ends because nobody
/// holds it any more.
atg_status_t atg_attr_get_owner_subgraph(
    const atg_graph_t* graph, atg_attr_id_t attr, atg_subgraph_id_t* out_subgraph);

/// Snapshot of the primary node/body reservation, version, and attribute flags.
typedef struct atg_attr_info_t {
    uint64_t reservation_offset;
    size_t reservation_size;
    uint64_t version;
    uint8_t flags;
} atg_attr_info_t;
/// Gets an attribute's primary node/body reservation, current version, and flags.
atg_status_t atg_attr_get_info(const atg_graph_t* graph, atg_attr_id_t attr, atg_attr_info_t* out_info);

/// Gets an attribute's flag bits.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter out_flags: Receives the attribute flag bits.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_get_flags(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_flags);
/// Replaces an attribute's flag bits.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter flags: The flags used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_set_flags(atg_graph_t* graph, atg_attr_id_t attr, uint8_t flags);
/// Checks whether an attribute currently stores a value.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter out_has_value: Receives whether a live value was copied.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_has_value(const atg_graph_t* graph, atg_attr_id_t attr, bool* out_has_value);
/// Gets the context an attribute's rule was made with. The rule keeps it.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter out_ctx: Receives the context, or null for a dead attribute or one that is not a rule.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_get_rule_ctx(const atg_graph_t* graph, atg_attr_id_t attr, void** out_ctx);
/// Gets the encoded value state of an attribute.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Parameter out_state: Receives bits of `atg_value_state_t`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_get_value_state(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_state);
/// Invalidates an attribute's cached value so it can be recomputed. An input stays up to date: only its readers do not.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_invalidate_value(atg_graph_t* graph, atg_attr_id_t attr);
/// Makes a rule run again because what it keeps of its own has changed. Unlike `atg_attr_invalidate_value`, it tells
/// nothing to the updates under way if the rule was already out of date.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_invalidate_body(atg_graph_t* graph, atg_attr_id_t attr);
/// Begins a traced body-modification span for `attr`.
atg_status_t atg_attr_begin_modify(atg_graph_t* graph, atg_attr_id_t attr);
/// Ends a traced body-modification span for `attr`.
atg_status_t atg_attr_end_modify(atg_graph_t* graph, atg_attr_id_t attr);
/// Explicitly registers a dependency edge from `source` to `consumer`. Each call adds one more, apart from the one that
/// the rule has if it reads `source`.
/// - Parameter graph: The graph used by this operation.
/// - Parameter consumer: The direct attribute that depends on `source`.
/// - Parameter source: The dependency attribute identifier.
/// - Parameter always: Whether the edge survives pruning when unread during evaluation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_add_input(
    atg_graph_t* graph, atg_attr_id_t consumer, atg_attr_id_t source, bool always);

/// Executes a callback with `attr` installed as the current attribute outside its
/// own evaluation (`AnyRuleContext.update`).
/// - Parameter cb: Called once with `user_ctx` while the attribute is current.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_with_update(
    atg_graph_t* graph, atg_attr_id_t attr, atg_callback_fn cb, void* user_ctx);
/// Executes a callback in the place of the rule of `attr`, as `atg_attr_with_update` does, with a context to read
/// (ABI 1.11).
///
/// What is read with the context is an input of `attr`, at least until its rule has run once more. There is no output to
/// give there: `atg_eval_set_output` fails.
/// - Parameter cb: Called once with a context that is valid only for this callback, and `user_ctx`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_with_evaluation(
    atg_graph_t* graph, atg_attr_id_t attr, atg_rule_eval_fn cb, void* user_ctx);
/// Makes every rule of the graph run again when it is needed, with all its inputs changed for it.
///
/// Values are kept until then, those of the inputs are not touched, and no callback is called. Native stops the program
/// if it is called while a rule runs; here it is taken.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_invalidate_all_values(atg_graph_t* graph);
/// Checks whether an attribute handle remains valid.
/// - Parameter graph: The graph used by this operation.
/// - Parameter attr: The attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_validate(const atg_graph_t* graph, atg_attr_id_t attr);

/* =========================================================================
 * Block 3 Functions (ABI 1.2): Owned Strings, Tracing, Profiling, Tree,
 * Description/Search/ArchiveJSON, and TCP DebugServer
 * ========================================================================= */

/// Identifier of a recorded tree element.
typedef uint64_t atg_tree_elem_id_t;
/// Identifier of a registered named trace event.
typedef uint32_t atg_named_event_id_t;
/// Bit mask selecting trace event kinds.
typedef uint32_t atg_trace_mask_t;

/// Native-schema trace table (mirrors the native AGTraceType slot layout). Slots
/// left null are not called; each callback receives `context` first. Input option
/// bits: bit 0 unprefetched, bit 2 always-enabled.
typedef struct atg_trace_table_t {
    uint64_t version;
    void (*begin_trace)(void* context);
    void (*end_trace)(void* context);
    void (*begin_subgraph_update)(void* context, atg_subgraph_id_t subgraph, uint64_t flags);
    void (*end_subgraph_update)(void* context, atg_subgraph_id_t subgraph);
    void (*begin_node_update)(void* context, atg_attr_id_t attr);
    void (*end_node_update)(void* context, atg_attr_id_t attr, bool changed);
    void (*begin_value_update)(void* context, atg_attr_id_t attr);
    void (*end_value_update)(void* context, atg_attr_id_t attr, bool changed);
    void (*begin_graph_update)(void* context);
    void (*end_graph_update)(void* context);
    void (*begin_graph_invalidation)(void* context, atg_attr_id_t attr);
    void (*end_graph_invalidation)(void* context, atg_attr_id_t attr);
    void (*begin_modify_node)(void* context, atg_attr_id_t attr);
    void (*end_modify_node)(void* context, atg_attr_id_t attr);
    void (*begin_event)(void* context, atg_attr_id_t attr, const char* event_name);
    void (*end_event)(void* context, atg_attr_id_t attr, const char* event_name);
    void (*graph_created)(void* context);
    void (*graph_destroy)(void* context);
    void (*graph_needs_update)(void* context);
    void (*subgraph_created)(void* context, atg_subgraph_id_t subgraph);
    void (*subgraph_destroy)(void* context, atg_subgraph_id_t subgraph);
    void (*subgraph_add_child)(void* context, atg_subgraph_id_t subgraph, atg_subgraph_id_t child);
    void (*subgraph_remove_child)(void* context, atg_subgraph_id_t subgraph, atg_subgraph_id_t child);
    void (*node_added)(void* context, atg_attr_id_t attr);
    void (*node_add_edge)(void* context, atg_attr_id_t attr, atg_attr_id_t input, uint8_t input_options);
    void (*node_remove_edge)(void* context, atg_attr_id_t attr, atg_attr_id_t input);
    void (*node_set_edge_pending)(void* context, atg_attr_id_t attr, atg_attr_id_t input, bool pending);
    void (*node_set_dirty)(void* context, atg_attr_id_t attr, bool dirty);
    void (*node_set_pending)(void* context, atg_attr_id_t attr, bool pending);
    void (*node_set_value)(void* context, atg_attr_id_t attr, const void* value);
    void (*node_mark_value)(void* context, atg_attr_id_t attr);
    void (*indirect_node_added)(void* context, atg_attr_id_t attr);
    void (*indirect_node_set_source)(void* context, atg_attr_id_t attr, atg_attr_id_t source);
    void (*indirect_node_set_dependency)(void* context, atg_attr_id_t attr, atg_attr_id_t dependency);
    void (*profile_mark)(void* context, const char* event_name);
    void (*custom_event)(void* context, const char* event_name);
    void (*named_event)(void* context, uint32_t event_id, atg_attr_id_t subject);
    void (*set_deadline)(void* context, uint64_t deadline_ns);
    void (*passed_deadline)(void* context);
    void (*compare_failed)(void* context, atg_attr_id_t attr);
} atg_trace_table_t;

/// Installs a native-schema trace table (copied); a null `table` removes it.
/// - Parameter user_ctx: Passed as the first argument of every callback.
atg_status_t atg_graph_set_trace_table(
    atg_graph_t* graph, const atg_trace_table_t* table, void* user_ctx, atg_destroy_ctx_fn destroy_ctx);

#define ATG_TRACE_MASK_ALL (~(atg_trace_mask_t)0u)

/* Heap-allocated UTF-8 string owned by the caller; release via atg_string_free. */
/// Caller-owned UTF-8 string returned by the ABI; release it with `atg_string_free`.
typedef struct atg_string_t {
    char* data;
    size_t len;
} atg_string_t;

/// Releases a string allocated by the C ABI.
/// - Parameter str: The caller-owned string returned by the C ABI.
void atg_string_free(atg_string_t str);

/* Tracing. */
/// Kinds of events emitted to graph trace callbacks.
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

/// Borrowed event record valid only while its trace callback runs.
typedef struct atg_trace_event_t {
    uint64_t timestamp_ns;
    atg_trace_event_kind_t kind;
    uint64_t graph_id;
    uint64_t primary;
    uint64_t secondary;
    bool changed;
    const char* name; /* Borrowed UTF-8 string valid only during the callback. */
} atg_trace_event_t;

/// Callback that receives a borrowed trace event and caller context.
/// - Parameter event: An event record valid only during this call.
/// - Parameter user_ctx: The state supplied during trace registration.
typedef void (*atg_trace_cb_fn)(const atg_trace_event_t* event, void* user_ctx);

/// Registers a trace callback for selected graph events.
/// The graph owns `user_ctx` after successful registration and releases it through `destroy_ctx`.
/// - Parameter graph: The graph used by this operation.
/// - Parameter cb: The callback invoked for matching events.
/// - Parameter user_ctx: Caller-provided state retained until the callback registration is removed.
/// - Parameter destroy_ctx: Optional callback that releases `user_ctx` when its registration ends.
/// - Parameter mask: The trace event mask.
/// - Parameter out_token: Receives a token used to remove the registration.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_add(
    atg_graph_t* graph,
    atg_trace_cb_fn cb,
    void* user_ctx,
    atg_destroy_ctx_fn destroy_ctx,
    atg_trace_mask_t mask,
    atg_unique_id_t* out_token);
/// Removes a trace callback registration.
/// - Parameter graph: The graph used by this operation.
/// - Parameter token: The registration token.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_remove(atg_graph_t* graph, atg_unique_id_t token);
/// Prepares a registered trace for event delivery.
/// - Parameter graph: The graph used by this operation.
/// - Parameter token: The registration token.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_prepare(atg_graph_t* graph, atg_unique_id_t token);

/// Starts the continuous trace recorder into `path` (or a temp file when null),
/// capturing events matching `mask`.
atg_status_t atg_trace_start(atg_graph_t* graph, const char* path, atg_trace_mask_t mask);
/// Flushes the recorder buffer to its file and stops recording.
atg_status_t atg_trace_stop(atg_graph_t* graph);
/// Rewrites the recorder file from the buffered events.
atg_status_t atg_trace_sync(atg_graph_t* graph);
/// Discards the recorder's buffered events.
atg_status_t atg_trace_reset(atg_graph_t* graph);
/// Reports whether the continuous trace recorder is running.
atg_status_t atg_trace_is_active(atg_graph_t* graph, bool* out_active);
/// Copies the recorder's file path; release with `atg_string_free`.
atg_status_t atg_trace_copy_path(atg_graph_t* graph, atg_string_t* out_str);
/// Reports whether `event_mask` (a single event bit) is captured while tracing.
atg_status_t atg_trace_event_enabled(atg_graph_t* graph, atg_trace_mask_t event_mask, bool* out_enabled);
/// Registers an event name for later trace records.
/// - Parameter subsystem: The event subsystem name.
/// - Parameter name: The event name or output path.
/// - Parameter out_event_id: Receives the registered event identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_register_named_event(
    const char* subsystem, const char* name, atg_named_event_id_t* out_event_id);
/// Records an occurrence of a registered named event.
/// - Parameter graph: The graph used by this operation.
/// - Parameter event_id: The registered event identifier.
/// - Parameter subject: The identifier associated with the event.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_record_named_event(
    atg_graph_t* graph, atg_named_event_id_t event_id, uint64_t subject);
/// Records a custom named event on a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter name: The event name or output path.
/// - Parameter subject: The identifier associated with the event.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_trace_record_custom_event(
    atg_graph_t* graph, const char* name, uint64_t subject);

/* Profiling. */
/// Starts profiling a graph.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_start(atg_graph_t* graph);
/// Stops profiling a graph.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_stop(atg_graph_t* graph);
/// Checks whether profiling is active for a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_enabled: Receives whether the feature is enabled.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_is_enabled(const atg_graph_t* graph, bool* out_enabled);
/// Clears profile measurements for a graph.
/// - Parameter graph: The graph used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_reset(atg_graph_t* graph);
/// Starts process-wide graph profiling.
void atg_profile_start_global(void);
/// Stops process-wide graph profiling.
void atg_profile_stop_global(void);
/// Checks whether process-wide profiling is active.
/// - Returns: Whether the queried condition is true.
bool atg_profile_is_global_enabled(void);
/// Clears process-wide profile measurements.
void atg_profile_reset_global(void);
/// Adds a named mark to a graph profile.
/// - Parameter graph: The graph used by this operation.
/// - Parameter label: The mark label.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_mark(atg_graph_t* graph, const char* label);

/// Opens a timed profile event span with `label`; closed by `atg_profile_end_event`.
atg_status_t atg_profile_begin_event(atg_graph_t* graph, const char* label);
/// Closes the innermost open profile event span.
atg_status_t atg_profile_end_event(atg_graph_t* graph);
/// Gets the numbers of profiled attributes and marks.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_attr_count: Receives the number of profiled attributes.
/// - Parameter out_mark_count: Receives the number of profile marks.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_profile_get_counts(const atg_graph_t* graph, size_t* out_attr_count, size_t* out_mark_count);

/* Subgraph tree recording. */
/// Enables or disables tree recording for a graph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter enabled: Whether to enable the feature.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_set_should_record_tree(atg_graph_t* graph, bool enabled);
/// Checks whether tree recording is enabled.
/// - Parameter graph: The graph used by this operation.
/// - Parameter out_enabled: Receives whether the feature is enabled.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_should_record_tree(const atg_graph_t* graph, bool* out_enabled);
/// Begins a recorded tree element in a subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter value_attr: The attribute represented by the tree element.
/// - Parameter type_name: The value type name.
/// - Parameter flags: The flags used by this operation.
/// - Parameter out_elem: Receives the tree element identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_tree_begin_element(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t value_attr,
    const char* type_name,
    uint32_t flags,
    atg_tree_elem_id_t* out_elem);
/// Ends the current recorded tree element in a subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_tree_end_element(atg_graph_t* graph, atg_subgraph_id_t subgraph);
/// Attaches an attribute value to the current tree element.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter key: The key for the recorded value.
/// - Parameter attr: The attribute identifier.
/// - Parameter type_name: The value type name.
/// - Parameter flags: The flags used by this operation.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_tree_add_value(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    const char* key,
    atg_attr_id_t attr,
    const char* type_name,
    uint32_t flags);
/// Gets the recorded root tree element for a subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter out_elem: Receives the tree element identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_tree_get_root(const atg_graph_t* graph, atg_subgraph_id_t subgraph, atg_tree_elem_id_t* out_elem);

/* Description, search & JSON archive. */
/// Available graph description output formats.
typedef enum atg_description_format_t {
    ATG_DESC_TEXT = 0,
    ATG_DESC_DOT = 1,
    ATG_DESC_JSON = 2
} atg_description_format_t;

/// Copies a graph description in text, DOT, or JSON format.
/// - Parameter graph: The graph used by this operation.
/// - Parameter format: The requested description format.
/// - Parameter out_str: Receives a caller-owned UTF-8 string; release it with `atg_string_free`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_copy_description(
    const atg_graph_t* graph, atg_description_format_t format, atg_string_t* out_str);

/// Copies a graph description in native graph/dict v2 format.
/// - Parameter include_values: If non-zero, includes stored values.
/// - Parameter out_str: Receives a caller-owned UTF-8 string; release with `atg_string_free`.
atg_status_t atg_graph_copy_dict_description(
    const atg_graph_t* graph, int include_values, atg_string_t* out_str);

/// Copies a text description including stored values, truncating each value to
/// `truncation_limit` characters (0 = no limit).
atg_status_t atg_graph_copy_description_ex(
    const atg_graph_t* graph, int include_values, size_t truncation_limit, atg_string_t* out_str);
/// Writes a graph archive to a JSON file.
/// - Parameter graph: The graph used by this operation.
/// - Parameter path: The destination file path.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_graph_archive_json(const atg_graph_t* graph, const char* path);
/// Searches graph attributes matching the supplied filters.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph_filter: The subgraph to search, or zero for all subgraphs.
/// - Parameter flags_mask: The attribute flag mask to match.
/// - Parameter only_dirty: Whether to include only dirty attributes.
/// - Parameter only_with_value: Whether to include only attributes with values.
/// - Parameter out_attrs: Caller storage for up to `capacity` matching attribute identifiers.
/// - Parameter capacity: The number of entries available in `out_attrs`.
/// - Parameter out_total_count: Receives the total number of matches, even when `capacity` is smaller.
/// - Returns: `ATG_OK` on success, or an error status.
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
/// Access mode for the process-wide TCP debug server.
typedef enum atg_debug_server_mode_t {
    ATG_DEBUG_SERVER_NONE = 0,
    ATG_DEBUG_SERVER_LOCAL = 1,
    ATG_DEBUG_SERVER_NETWORK = 2
} atg_debug_server_mode_t;

/// Starts the process-wide TCP debug server.
/// - Parameter mode: The debug server access mode.
/// - Parameter port: The requested port; zero lets the system choose one.
/// - Parameter out_started: Receives whether a server was started.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_debug_server_start(atg_debug_server_mode_t mode, uint16_t port, bool* out_started);
/// Stops the process-wide TCP debug server.
void atg_debug_server_stop(void);
/// Checks whether the TCP debug server is running.
/// - Returns: Whether the queried condition is true.
bool atg_debug_server_is_running(void);
/// Gets the port used by the TCP debug server.
/// - Returns: The active TCP port, or zero when unavailable.
uint16_t atg_debug_server_port(void);
/// Copies the debug server URL into caller-owned storage.
/// - Parameter out_url: Receives a caller-owned URL string; release it with `atg_string_free`.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_debug_server_copy_url(atg_string_t* out_url);
/// Handles pending debug server requests for a bounded interval.
/// - Parameter timeout_ms: The maximum polling time in milliseconds.
/// - Parameter out_handled: Receives the number of handled requests.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_debug_server_poll(uint32_t timeout_ms, size_t* out_handled);
/// Polls with `graph` available to requests of the form `GRAPH/DICT <token>\n`.
/// The token comes from `atg_debug_server_copy_url`. The reply is one line of
/// graph/dict v2 JSON with stored values omitted. The graph is borrowed for this call.
atg_status_t atg_debug_server_poll_graph(const atg_graph_t* graph, uint32_t timeout_ms, size_t* out_handled);

/* =========================================================================
 * Block 4 Functions (ABI 1.3): Cooperative Cancellation & Cached Attributes
 * ========================================================================= */

/// Requests cooperative cancellation of the active rule evaluation.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_cancel_update(atg_eval_ctx_t* ctx);
/// Checks whether the active evaluation was cancelled.
/// - Parameter ctx: The context used by this operation; evaluation contexts are borrowed for one callback.
/// - Parameter out_cancelled: Receives whether the current evaluation was cancelled.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_eval_was_cancelled(const atg_eval_ctx_t* ctx, bool* out_cancelled);

/// Finds or creates a cached rule attribute for a key.
/// The cache is owned by the graph and scoped to the supplied subgraph.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter key_hash: The stable cache key hash.
/// - Parameter desc: The descriptor defining the value or rule.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
atg_status_t atg_attr_read_cached(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr);

/// Looks up a cached rule attribute without creating it.
/// A zero result means the cache has no matching attribute.
/// - Parameter graph: The graph used by this operation.
/// - Parameter subgraph: The subgraph identifier used by this operation.
/// - Parameter key_hash: The stable cache key hash.
/// - Parameter value_type: The registered value type.
/// - Parameter out_attr: Receives the resulting attribute identifier.
/// - Returns: `ATG_OK` on success, or an error status.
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
