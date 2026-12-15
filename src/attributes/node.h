// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  node.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/attribute.h"
#include "rules/task.h"
#include "pages/zone.h"
#include <any>
#include <functional>
#include <memory>
#include <typeindex>
#include <vector>
namespace atg {
/// Directed dependency edge recorded on a consumer node pointing to its upstream `source`.
struct InputEdge {
    Id source;
    std::uint64_t seen = 0;
    bool read = false, changed = true, always = false, keepForNextRun = false, prefetches = true;
    Id outputTarget;
};
class Context;
/// Classification of a node in the graph.
enum class NodeKind {
    /// Standard input, external, or rule attribute.
    direct,
    /// Immutable byte-offset or slice projection over another attribute.
    offset,
    /// Mutable indirect attribute forwarding reads to a redirectable source.
    indirect
};
/// Internal node storage record held inside ``NodeTable``.
struct Node {
    Id id, owner;
    NodeKind kind = NodeKind::direct;
    Id source, initialSource, dependency;
    std::function<std::any(const std::any&)> project;
    std::size_t outputCount = 0;
    std::any value, body, observed;
    bool sticky = false, fullRange = false, needsInitialUpdate = false;
    std::uint8_t flags = 0;
    std::uint64_t flagSequence = 0;
    std::type_index type{typeid(void)};
    std::function<bool(const std::any&, const std::any&)> equal;
    Block reservation, valueReservation, inputBlock, outputBlock;
    std::size_t inputCapacity = 0, outputCapacity = 0;
    std::vector<InputEdge> inputs;
    std::vector<Id> outputs;
    std::uint64_t version = 0;
    bool dirty = false, force = false, pendingView = false, reused = false, selfModified = false, bodyModified = false;
    /// Whether the last update was cancelled while retaining its provisional value.
    bool cancelledUpdate = false;
    Layout valueLayout;
    std::function<RuleTask(Context&)> evaluate;
    std::vector<std::pair<std::uint64_t, std::function<void()>>> valueObservers;
};
}
