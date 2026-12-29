// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  atg_c_attr.cpp
//  Created by erhusoft on 2026-12-13.

#include "c_abi/atg_c_internal.h"

extern "C" {

atg_status_t atg_attr_create_input(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_type_id_t value_type,
    atg_compare_mode_t compare_mode,
    const void* initial_value,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    auto type = graph->findType(value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    if (type->size > 0 && !initial_value)
        return setError(ATG_ERR_INVALID_ARG, "initial_value is null");
    try {
        CValue val(type, compare_mode, initial_value);
        auto attr = graph->graph.input<CValue>(toId(subgraph), std::move(val), atg::Layout{}, layout(*type));
        graph->attributes.record(attr.id.raw(), value_type, compare_mode);
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    void* out_value) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    const auto* it = graph->attributes.find(attr);
    if (!it || !graph->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->type != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = graph->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !out_value)
        return setError(ATG_ERR_INVALID_ARG, "out_value is null");
    try {
        graph->graph.prepareExternalRead(toId(attr));
        const auto& stored = graph->graph.stored(atg::Attribute<CValue>{toId(attr)});
        type->copyInit(out_value, stored.ptr);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_set_value(
    atg_graph_t* graph,
    atg_attr_id_t attr,
    atg_type_id_t expected_type,
    const void* new_value,
    bool* out_changed) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (attr == ATG_ATTR_NIL) return setError(ATG_ERR_INVALID_HANDLE, "nil attribute");
    const auto* it = graph->attributes.find(attr);
    if (!it || !graph->graph.contains(toId(attr)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    if (it->type != expected_type)
        return setError(ATG_ERR_TYPE_MISMATCH, "expected_type mismatch");
    auto type = graph->findType(expected_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (type->size > 0 && !new_value)
        return setError(ATG_ERR_INVALID_ARG, "new_value is null");
    if (it->readOnly)
        return setError(ATG_ERR_INVALID_HANDLE, "cannot write to offset attribute");
    try {
        auto mode = it->mode;
        auto beforeVersion = graph->graph.version(toId(attr));
        CValue val(type, mode, new_value);
        graph->graph.set(atg::Attribute<CValue>{toId(attr)}, std::move(val));
        // Those told of the change may have ended it.
        if (out_changed)
            *out_changed = !graph->graph.contains(toId(attr)) || graph->graph.version(toId(attr)) != beforeVersion;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}
atg_status_t atg_attr_with_update(atg_graph_t* graph, atg_attr_id_t attr, atg_callback_fn cb, void* user_ctx) {
    if (!graph || !cb) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        struct Ctx {
            atg_callback_fn cb;
            void* user_ctx;
        } ctx{cb, user_ctx};
        graph->graph.withUpdate(toId(attr), [&ctx] { ctx.cb(ctx.user_ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}
atg_status_t atg_attr_with_evaluation(atg_graph_t* graph, atg_attr_id_t attr, atg_rule_eval_fn cb, void* user_ctx) {
    if (!graph || !cb) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!graph->graph.contains(toId(attr))) return setError(ATG_ERR_INVALID_HANDLE, "invalid or dead attribute");
    try {
        atg_eval_ctx evaluation;
        evaluation.owner = graph;
        evaluation.selfId = toId(attr);
        graph->graph.withUpdate(evaluation.selfId, [&] { cb(&evaluation, user_ctx); });
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_indirect(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    size_t logical_size,
    atg_attr_id_t* out_attr) {
    (void)logical_size;
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    const auto* found = graph->attributes.find(source);
    if (!found || !graph->graph.contains(toId(source)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid source attribute");
    const auto sourceRecord = *found;
    try {
        auto attr = graph->graph.indirect<CValue>(toId(subgraph), atg::Attribute<CValue>{toId(source)});
        graph->attributes.record(attr.id.raw(), sourceRecord.type, sourceRecord.mode);
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_get_source(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_source) {
    if (!graph || !out_source) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!graph->graph.contains(toId(indirect))) return setError(ATG_ERR_INVALID_HANDLE, "invalid indirect");
    try {
        *out_source = graph->graph.source(toId(indirect)).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_set_source(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t new_source) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (new_source == ATG_ATTR_NIL) return atg_indirect_reset_source(graph, indirect);
    const auto* itInd = graph->attributes.find(indirect);
    const auto* itSrc = graph->attributes.find(new_source);
    if (!itInd || !itSrc)
        return setError(ATG_ERR_INVALID_HANDLE, "invalid attribute");
    if (itInd->type != itSrc->type)
        return setError(ATG_ERR_TYPE_MISMATCH, "indirect source type mismatch");
    try {
        graph->graph.setSource(toId(indirect), toId(new_source));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_reset_source(atg_graph_t* graph, atg_attr_id_t indirect) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.resetSource(toId(indirect));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_get_dependency(const atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t* out_dep) {
    if (!graph || !out_dep) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (!graph->graph.contains(toId(indirect))) return setError(ATG_ERR_INVALID_HANDLE, "invalid indirect");
    try {
        *out_dep = graph->graph.dependency(toId(indirect)).raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_indirect_set_dependency(atg_graph_t* graph, atg_attr_id_t indirect, atg_attr_id_t dep) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        graph->graph.setDependency(toId(indirect), toId(dep));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_create_offset(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    atg_attr_id_t source,
    atg_type_id_t field_type,
    size_t byte_offset,
    atg_compare_mode_t compare_mode,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    const auto* itSrc = graph->attributes.find(source);
    if (!itSrc || !graph->graph.contains(toId(source)))
        return setError(ATG_ERR_INVALID_HANDLE, "invalid source attribute");
    auto srcType = graph->findType(itSrc->type);
    auto fldType = graph->findType(field_type);
    if (!srcType || !fldType) return setError(ATG_ERR_TYPE_MISMATCH, "unknown type");
    if (byte_offset > srcType->size || fldType->size > srcType->size - byte_offset)
        return setError(ATG_ERR_OUT_OF_RANGE, "offset range exceeds source layout");
    const bool isWhole = compare_mode == ATG_COMPARE_AS_WHOLE && byte_offset == 0 && fldType->size == srcType->size;
    if (isWhole && fldType == srcType && graph->graph.isView(toId(source))) {
        *out_attr = source;
        return ATG_OK;
    }
    try {
        auto id = graph->graph.createCustomOffset(
            toId(subgraph),
            toId(source),
            std::type_index(typeid(CValue)),
            layout(*fldType),
            [fldType, byte_offset, compare_mode](const std::any& whole, std::any& part) {
                auto* place = std::any_cast<CValue>(&part);
                if (!place) place = &part.emplace<CValue>();
                place->show(std::any_cast<const CValue&>(whole), fldType, compare_mode, byte_offset);
            },
            [](const std::any& a, const std::any& b) {
                return std::any_cast<const CValue&>(a) == std::any_cast<const CValue&>(b);
            },
            byte_offset,
            isWhole);
        graph->attributes.record(id.raw(), field_type, compare_mode, true);
        *out_attr = id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_weak_create(const atg_graph_t* graph, atg_attr_id_t attr, atg_weak_attr_id_t* out_weak) {
    if (!graph || !out_weak) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_weak = (attr != ATG_ATTR_NIL && graph->graph.contains(toId(attr))) ? attr : ATG_WEAK_ATTR_NIL;
    return ATG_OK;
}

atg_status_t atg_weak_resolve(const atg_graph_t* graph, atg_weak_attr_id_t weak, atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_attr = (weak != ATG_WEAK_ATTR_NIL && graph->graph.contains(toId(weak))) ? weak : ATG_ATTR_NIL;
    return ATG_OK;
}

atg_status_t atg_weak_get_value(
    atg_graph_t* graph,
    atg_weak_attr_id_t weak,
    atg_type_id_t expected_type,
    void* out_value,
    bool* out_has_value) {
    if (!graph || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (weak == ATG_WEAK_ATTR_NIL || !graph->graph.contains(toId(weak)) || !graph->graph.hasLiveTerminal(toId(weak))) {
        *out_has_value = false;
        return ATG_OK;
    }
    if (!out_value) {
        *out_has_value = true;
        return ATG_OK;
    }
    auto status = atg_attr_get_value(graph, weak, expected_type, out_value);
    if (status == ATG_OK) *out_has_value = true;
    else *out_has_value = false;
    return status;
}

atg_status_t atg_attr_get_owner_graph(const atg_graph_t* graph, atg_attr_id_t attr, uint64_t* out_graph_id) {
    if (!graph || !out_graph_id) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        graph->graph.validate(toId(attr));
        *out_graph_id = graph->graph.counter(atg::CounterQueryType::graphID);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_owner_subgraph(
    const atg_graph_t* graph, atg_attr_id_t attr, atg_subgraph_id_t* out_subgraph) {
    if (!graph || !out_subgraph) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        const auto id = toId(attr);
        graph->graph.validate(id);
        const auto owner = graph->graph.owner(id);
        *out_subgraph = graph->graph.isLetGo(owner) ? ATG_SUBGRAPH_NIL : owner.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_info(const atg_graph_t* graph, atg_attr_id_t attr, atg_attr_info_t* out_info) {
    if (!graph || !out_info) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        const auto id = toId(attr);
        graph->graph.validate(id);
        const auto reservation = graph->graph.reservation(id);
        *out_info = atg_attr_info_t{
            reservation.offset(), reservation.size, graph->graph.version(id), graph->graph.flags(id)};
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_flags(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_flags) {
    if (!graph || !out_flags) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_flags = graph->graph.flags(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_set_flags(atg_graph_t* graph, atg_attr_id_t attr, uint8_t flags) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.setFlags(toId(attr), flags);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_has_value(const atg_graph_t* graph, atg_attr_id_t attr, bool* out_has_value) {
    if (!graph || !out_has_value) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_has_value = graph->graph.hasValue(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_get_rule_ctx(const atg_graph_t* graph, atg_attr_id_t attr, void** out_ctx) {
    if (!graph || !out_ctx) return setError(ATG_ERR_INVALID_ARG, "null argument");
    *out_ctx = nullptr;
    if (!graph->graph.contains(toId(attr))) return ATG_OK;
    if (const auto* rule = graph->graph.ruleFunction<RuleFunction>(toId(attr))) *out_ctx = rule->record->ctx;
    return ATG_OK;
}

atg_status_t atg_attr_get_value_state(const atg_graph_t* graph, atg_attr_id_t attr, uint8_t* out_state) {
    if (!graph || !out_state) return setError(ATG_ERR_INVALID_ARG, "null argument");
    try {
        *out_state = static_cast<uint8_t>(graph->graph.valueState(toId(attr)));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_invalidate_value(atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidateValue(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_invalidate_body(atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.invalidateValue(toId(attr), false);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_begin_modify(atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.beginModify(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_end_modify(atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.endModify(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_add_input(
    atg_graph_t* graph, atg_attr_id_t consumer, atg_attr_id_t source, bool always) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.addInput(toId(consumer), toId(source), always);
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_validate(const atg_graph_t* graph, atg_attr_id_t attr) {
    if (!graph) return setError(ATG_ERR_INVALID_ARG, "graph is null");
    try {
        graph->graph.validate(toId(attr));
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_read_cached(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    const atg_rule_desc_t* desc,
    atg_attr_id_t* out_attr) {
    if (!graph || !desc || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    if (!isDescriptor<atg_rule_desc_t>(desc->struct_size))
        return setError(ATG_ERR_INVALID_ARG, "invalid atg_rule_desc_t struct_size");
    if (!desc->eval) return setError(ATG_ERR_INVALID_ARG, "rule eval callback is null");
    auto type = graph->findType(desc->value_type);
    if (!type) return setError(ATG_ERR_TYPE_MISMATCH, "unknown value_type");
    try {
        struct CompositeKey {
            atg_type_id_t tid;
            uint64_t key;
            bool operator==(const CompositeKey&) const = default;
        };
        struct KeyHash {
            std::size_t operator()(const CompositeKey& k) const noexcept {
                return std::hash<uint64_t>{}(k.key) ^ (std::hash<uint64_t>{}(k.tid) << 1);
            }
        };
        (void)KeyHash{};
        // Encode (value_type, key_hash) into a unique uint64_t pair key via std::pair<uint64_t,uint64_t> or string.
        std::string compositeKey = std::to_string(desc->value_type) + ":" + std::to_string(key_hash);
        RuleFunction rule(graph, type, *desc);
        rule.record->eval = desc->eval;
        const auto threads = rule.threads;

        auto attr = graph->graph.cached<CValue>(
            toId(subgraph),
            compositeKey,
            [&](atg::Id owner) -> atg::Attribute<CValue> {
                std::optional<CValue> initial;
                if (desc->initial_value) initial.emplace(type, desc->compare_mode, desc->initial_value);
                const auto made = graph->graph.stateful<CValue>(
                    owner, std::move(rule), std::move(initial), bodyLayout(*desc), layout(*type));
                declareThreads(graph->graph, made.id, threads);
                return made;
            });
        graph->attributes.record(attr.id.raw(), desc->value_type, desc->compare_mode);
        *out_attr = attr.id.raw();
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

atg_status_t atg_attr_read_cached_if_exists(
    atg_graph_t* graph,
    atg_subgraph_id_t subgraph,
    uint64_t key_hash,
    atg_type_id_t value_type,
    atg_attr_id_t* out_attr) {
    if (!graph || !out_attr) return setError(ATG_ERR_INVALID_ARG, "null argument");
    if (graph->graph.isInvalidated()) return setError(ATG_ERR_GRAPH_INVALIDATED, "graph is invalidated");
    try {
        std::string compositeKey = std::to_string(value_type) + ":" + std::to_string(key_hash);
        auto found = graph->graph.cachedIfExists<CValue>(toId(subgraph), compositeKey);
        *out_attr = found ? found->id.raw() : ATG_ATTR_NIL;
        return ATG_OK;
    } catch (const std::exception& ex) {
        return translateException(ex);
    }
}

} // extern "C"
