#include "rules/context.h"
#include "tests/check.h"
#include <chrono>
#include <filesystem>
#include <fstream>
#include <string>

// External update contexts and introspection surface: withUpdate, description
// options, profile event spans, and the live tracing recorder.
int main() {
    using namespace atg;

    // 1. withUpdate runs a body with the attribute current, restoring afterwards
    //    (native AGGraphWithUpdate; pinned by Compute's RuleContextTests).
    {
        Graph g;
        auto attribute = g.input<int>(g.root(), 1);
        Id seen{};
        int calls = 0;
        g.withUpdate(attribute.id, [&] {
            seen = g.currentAttribute();
            ++calls;
        });
        CHECK(calls == 1);
        CHECK(seen == attribute.id);
        CHECK(g.currentAttribute() == Id{});

        // Nested updates restore the outer current attribute.
        auto other = g.input<int>(g.root(), 2);
        g.withUpdate(attribute.id, [&] {
            g.withUpdate(other.id, [&] { CHECK(g.currentAttribute() == other.id); });
            CHECK(g.currentAttribute() == attribute.id);
        });
        CHECK(g.currentAttribute() == Id{});

        rejects([&] { g.withUpdate(Id{}, [] {}); });
    }

    // 2. Description options: include stored values and truncate long ones.
    {
        Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto plain = g.description();
        CHECK(plain.find("value=") == std::string::npos);
        auto source = g.input<int>(sg, 42);
        (void)source;

        DescriptionOptions options;
        options.includeValues = true;
        auto withValues = g.description(options);
        CHECK(withValues.find("value=42") != std::string::npos);

        auto text = g.input<std::string>(sg, std::string(200, 'x'));
        (void)text;
        options.truncationLimit = 16;
        auto truncated = g.description(options);
        CHECK(truncated.find(std::string(200, 'x')) == std::string::npos);
        CHECK(truncated.find(std::string(16, 'x')) != std::string::npos);
    }

    // 3. Profile event spans: begin/end pairs with durations in the snapshot.
    {
        Graph g;
        auto source = g.input<int>(g.root(), 1);
        auto rule = g.rule<int>(g.root(), [source](Context& c) -> RuleTask {
            co_return (co_await c.read(source)) + 1;
        });
        g.setProfilingEnabled(true);
        CHECK(g.value(rule) == 2);

        g.beginProfileEvent("phase");
        g.set(source, 2);
        CHECK(g.value(rule) == 3);
        g.endProfileEvent();

        auto snap = g.profileSnapshot();
        CHECK(snap.spans.size() == 1);
        CHECK(snap.spans[0].label == "phase");
        CHECK(snap.spans[0].endNs >= snap.spans[0].beginNs);

        // Nested spans close innermost first, so spans appear in close order.
        g.beginProfileEvent("outer");
        g.beginProfileEvent("inner");
        g.endProfileEvent();
        g.endProfileEvent();
        snap = g.profileSnapshot();
        CHECK(snap.spans.size() == 3);
        CHECK(snap.spans[1].label == "inner");
        CHECK(snap.spans[2].label == "outer");

        g.resetProfile();
        CHECK(g.profileSnapshot().spans.empty());
        rejects([&] { g.endProfileEvent(); });
    }

    // 4. Live tracing: continuous recorder with queryable state, sync, and reset.
    {
        Graph g;
        auto source = g.input<int>(g.root(), 1);
        const auto path =
            (std::filesystem::temp_directory_path() / "atg_batch_b_live.ag-trace").string();

        g.startTracing(path);
        CHECK(g.isTracingActive());
        CHECK(g.tracingPath() == path);
        CHECK(g.traceEventEnabled(TraceEventKind::setValue));

        g.set(source, 2); // Recorded into the live buffer.
        g.recordNamedEvent("custom.tick", source.id);
        g.syncTracing();
        {
            std::ifstream in(path);
            std::string firstLine;
            std::getline(in, firstLine);
            CHECK(firstLine == "AGTRACE v1");
        }

        g.resetTracing();
        g.stopTracing();
        CHECK(!g.isTracingActive());

        // A masked recorder skips disabled kinds.
        const auto maskedPath =
            (std::filesystem::temp_directory_path() / "atg_batch_b_masked.ag-trace").string();
        g.startTracing(maskedPath, traceEventBit(TraceEventKind::setValue));
        CHECK(!g.traceEventEnabled(TraceEventKind::markDirty));
        g.set(source, 3);           // setValue: recorded.
        g.invalidateValue(source.id); // markDirty: filtered out.
        g.stopTracing();
        {
            std::ifstream in(maskedPath);
            const std::string contents((std::istreambuf_iterator<char>(in)),
                                       std::istreambuf_iterator<char>());
            CHECK(contents.find("set_value") != std::string::npos);
            CHECK(contents.find("mark_dirty") == std::string::npos);
        }
        std::error_code ignored;
        std::filesystem::remove(path, ignored);
        std::filesystem::remove(maskedPath, ignored);
    }

    return 0;
}
