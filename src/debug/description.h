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
/// Filter options for ``Graph::findAttributes`` (`SearchOptions` in SwiftAttributeGraph).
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
}
