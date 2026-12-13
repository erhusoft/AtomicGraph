#include "rules/context.h"
#include "subgraphs/context.h"
#include "tests/check.h"
#include <cstddef>
#include <vector>

namespace {
struct Pair {
    std::uint32_t first;
    std::uint32_t second;
    bool operator==(const Pair&) const = default;
};
} // namespace

int main() {
    // 1. Edge block growing from 256 B to 512 B (align 4) must take a side-page,
    //    preserve the current page for small allocations, and recycle the 256 B block.
    {
        atg::Zone zone;
        auto anchor = zone.allocate(32, 8);
        CHECK(zone.pageCount() == 1);

        auto edge = zone.allocate(256, 4, true);
        CHECK(edge.page == anchor.page);
        CHECK(zone.pageCount() == 1);

        zone.reallocate(edge, 512, 4);
        CHECK(edge.page != anchor.page);
        CHECK(edge.size == 512);
        // Side-page for 512 B starting at offset 24 needs 2 pages (24 + 512 = 536 > 512).
        CHECK(zone.pageCount() == 3);

        // The returned 256 B edge block must be recycled for an exact 256 B edge request.
        auto recycled = zone.allocate(256, 4, true);
        CHECK(recycled.page == anchor.page);
        CHECK(zone.pageCount() == 3);
    }

    // 2. Returning a 10 B block starting at unaligned offset 25 leaves 7 B after aligning to 28,
    //    which is below the 8 B minimum and must NOT be recycled.
    {
        atg::Zone zone;
        auto first = zone.allocate(16, 8);
        auto pagesBefore = zone.pageCount();
        zone.give(atg::Block{first.page, 25, 10, first.local});
        auto next = zone.allocate(7, 4, true);
        CHECK(next.start != 28);
        CHECK(zone.pageCount() == pagesBefore);
    }

    // 3. Removing the last subgraph observer must keep the 24 B observer slot reserved
    //    (matching AG::Subgraph::remove_observer 0x1b1a5bcec), so re-adding an observer
    //    does not allocate a second 24 B block in the subgraph zone.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto obs1 = g.onInvalidate(sg, [] {});
        auto a0 = g.input<int>(sg, 0);
        auto a1 = g.input<int>(sg, 1);
        auto r0 = g.reservation(a0.id);
        auto r1 = g.reservation(a1.id);

        g.removeObserver(sg, obs1);
        (void)g.onInvalidate(sg, [] {});

        auto a2 = g.input<int>(sg, 2);
        auto r2 = g.reservation(a2.id);
        // Must reuse the existing observer slot rather than allocating another 24 B before a2.
        CHECK(r2.page == r1.page);
        CHECK(r2.start - r1.start == r1.start - r0.start);
    }

    // 4. GraphContext::invalidate() must defer invalidation like AG::Graph::Context::~Context (0x1b1a53084),
    //    so subgraphs are destroyed in LIFO batch order and observers see sibling subgraphs still alive.
    {
        atg::Graph g;
        auto ctx = g.makeSharedContext();
        auto sg1 = ctx->makeSubgraph(g.root());
        auto sg2 = ctx->makeSubgraph(g.root());

        std::vector<atg::Id> order;
        bool sg1SawSg2Alive = false;
        bool sg2SawSg1Alive = false;

        (void)g.onInvalidate(sg1, [&] {
            order.push_back(sg1);
            sg1SawSg2Alive = g.isLive(sg2);
        });
        (void)g.onInvalidate(sg2, [&] {
            order.push_back(sg2);
            sg2SawSg1Alive = g.isLive(sg1);
        });

        ctx->invalidate();

        CHECK(order.size() == 2);
        // LIFO batch: sg2 was enqueued after sg1, so sg2 flushes first while sg1 is still live.
        CHECK(order[0] == sg2);
        CHECK(order[1] == sg1);
        CHECK(sg2SawSg1Alive);
        CHECK(!sg1SawSg2Alive);
    }

    // 5. Invalidation traces emit setSource for live mutable IndirectAttribute whose source dies,
    //    and do NOT emit setSource for immutable Offset nodes.
    {
        atg::Graph g;
        atg::TraceRecorder rec;
        (void)g.addTrace(rec.callback());

        auto srcSG = g.makeSubgraph(g.root());
        auto dstSG = g.makeSubgraph(g.root());
        auto srcPair = g.input<Pair>(srcSG, Pair{10, 20});
        auto ind = g.indirect<Pair>(dstSG, srcPair);
        auto off = g.offset<Pair, std::uint32_t>(dstSG, srcPair, offsetof(Pair, second));

        rec.clear();
        g.invalidate(srcSG);

        int indirectSetSource = 0;
        int offsetSetSource = 0;
        for (const auto& ev : rec.events()) {
            if (ev.kind == atg::TraceEventKind::setSource) {
                if (ev.primary == ind.id && !ev.secondary) ++indirectSetSource;
                if (ev.primary == off.id) ++offsetSetSource;
            }
        }
        CHECK(indirectSetSource == 1);
        CHECK(offsetSetSource == 0);
    }

    return 0;
}
