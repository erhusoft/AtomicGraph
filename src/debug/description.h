// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  description.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "attributes/node.h"
#include "identity/id.h"
#include <cstdint>
#include <optional>
namespace atg {
/// Filter options for ``Graph::findAttributes``.
struct SearchOptions {
    /// If set, only match attributes owned by this subgraph.
    Id subgraph;
    /// If non-zero, only match attributes whose flags intersect this bitmask.
    std::uint8_t flagsMask = 0;
    /// If `true`, only match attributes currently marked dirty.
    bool onlyDirty = false;
    /// If `true`, only match attributes that currently hold a materialized value.
    bool onlyWithValue = false;
    /// If set, only match attributes of this ``NodeKind``.
    std::optional<NodeKind> kind;
};

/// Output options for ``Graph::description``.
struct DescriptionOptions {
    /// Appends each attribute's stored value to its line (known scalars are
    /// serialized; other types report their kind).
    bool includeValues = false;
    /// Truncates serialized values to this many characters (0 = no limit).
    std::size_t truncationLimit = 0;
};
}
