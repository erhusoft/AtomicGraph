// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  tree.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <cstdint>
#include <string>
#include <vector>
namespace atg {
/// Opaque 1-based identifier of a ``TreeElement`` within a ``Graph`` (`0` = null).
using TreeElementId = std::uint64_t;

/// Keyed attribute entry attached to a ``TreeElement`` (`AGTreeValue`).
struct TreeValue {
    /// User-supplied key describing this value entry.
    std::string key;
    /// Associated attribute identifier (may be null).
    Id attribute;
    /// Optional human-readable type name.
    std::string typeName;
    /// User flags attached to this tree value.
    std::uint32_t flags = 0;
};

/// Hierarchical debug/structure element owned by a ``Subgraph`` (`AGTreeElement`).
struct TreeElement {
    /// Identifier of this tree element.
    TreeElementId id = 0;
    /// Owning subgraph identifier.
    Id subgraph;
    /// Parent element identifier within the same subgraph (`0` for root).
    TreeElementId parent = 0;
    /// Primary attribute associated with this element (may be null).
    Id value;
    /// User-supplied flags for this element.
    std::uint32_t flags = 0;
    /// Optional human-readable type name.
    std::string typeName;
    /// Direct child element identifiers.
    std::vector<TreeElementId> children;
    /// Keyed ``TreeValue`` entries attached to this element.
    std::vector<TreeValue> values;
    /// Direct attribute ``Id``s created while this element was active.
    std::vector<Id> nodes;
};
}
