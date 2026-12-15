#include "rules/context.h"
#include "tests/check.h"
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>

int main() {
    // 1. Trace event mask filtering and prepareTrace snapshot replay.
    {
        atg::Graph g;
        auto sg = g.makeSubgraph(g.root());
        auto src = g.input<int>(sg, 5);
        auto doubled = g.rule<int>(sg, [src](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(src)) * 2;
        });
        auto ind = g.indirect<int>(sg, src);
        CHECK(g.value(doubled) == 10);

        atg::TraceRecorder onlySnapshot;
        atg::TraceRecorder onlySetValue;
        auto snapMask = atg::traceEventBit(atg::TraceEventKind::createSubgraph)
                      | atg::traceEventBit(atg::TraceEventKind::addChild)
                      | atg::traceEventBit(atg::TraceEventKind::addEdge)
                      | atg::traceEventBit(atg::TraceEventKind::setSource);
        auto tSnap = g.addTrace(onlySnapshot.callback(), snapMask);
        (void)g.addTrace(onlySetValue.callback(), atg::traceEventBit(atg::TraceEventKind::setValue));

        g.prepareTrace(tSnap);
        // onlySetValue must NOT receive prepareTrace replay intended for tSnap.
        CHECK(onlySetValue.events().empty());

        bool sawSG = false, sawChild = false, sawEdge = false, sawSrc = false;
        for (const auto& ev : onlySnapshot.events()) {
            if (ev.kind == atg::TraceEventKind::createSubgraph && ev.primary == sg) sawSG = true;
            if (ev.kind == atg::TraceEventKind::addChild && ev.primary == g.root() && ev.secondary == sg) sawChild = true;
            if (ev.kind == atg::TraceEventKind::addEdge && ev.primary == doubled.id && ev.secondary == src.id) sawEdge = true;
            if (ev.kind == atg::TraceEventKind::setSource && ev.primary == ind.id && ev.secondary == src.id) sawSrc = true;
        }
        CHECK(sawSG && sawChild && sawEdge && sawSrc);

        // setValue reaches onlySetValue, NOT onlySnapshot (filtered by mask).
        auto snapBefore = onlySnapshot.events().size();
        g.set(src, 9);
        CHECK(onlySnapshot.events().size() == snapBefore);
        CHECK(onlySetValue.events().size() == 1);
        CHECK(onlySetValue.events()[0].kind == atg::TraceEventKind::setValue);
    }

    // 2. Named event registration by subsystem + .ag-trace file export + archiveJSON.
    {
        atg::Graph g;
        atg::TraceRecorder rec;
        (void)g.addTrace(rec.callback());

        auto evId = atg::Graph::registerNamedEvent("SwiftUI", "LayoutPass");
        auto info = atg::Graph::namedEventInfo(evId);
        CHECK(info.has_value());
        CHECK(info->first == "SwiftUI");
        CHECK(info->second == "LayoutPass");
        CHECK(!atg::Graph::namedEventInfo(0).has_value());

        auto x = g.input<int>(g.root(), 42);
        g.recordNamedEvent(evId, x.id);

        bool sawNamed = false;
        for (const auto& ev : rec.events()) {
            if (ev.kind == atg::TraceEventKind::namedEvent && ev.name == "SwiftUI:LayoutPass" && ev.primary == x.id) {
                sawNamed = true;
            }
        }
        CHECK(sawNamed);

        const auto tmpDir = std::filesystem::temp_directory_path();
        const std::string tracePath = (tmpDir / "atg_hito7_test.ag-trace").string();
        CHECK(atg::writeTraceFile(tracePath, rec.events()));
        {
            std::ifstream in(tracePath);
            std::string firstLine;
            std::getline(in, firstLine);
            CHECK(firstLine == "AGTRACE v1");
        }
        std::remove(tracePath.c_str());

        const std::string jsonPath = (tmpDir / "atg_hito7_archive.json").string();
        CHECK(g.archiveJSON(jsonPath));
        {
            std::ifstream in(jsonPath);
            std::ostringstream ss;
            ss << in.rdbuf();
            auto content = ss.str();
            CHECK(content.find("\"graphID\":") != std::string::npos);
            CHECK(content.find("\"nodeList\":[") != std::string::npos);
        }
        std::remove(jsonPath.c_str());
    }

    // 3. Global profiling lifecycle + profile marks.
    {
        atg::Graph::stopGlobalProfiling();
        CHECK(!atg::Graph::isGlobalProfilingEnabled());

        atg::Graph g;
        auto s = g.input<int>(g.root(), 1);
        auto r = g.rule<int>(g.root(), [s](atg::Context& c) -> atg::RuleTask {
            co_return (co_await c.read(s)) + 1;
        });

        atg::Graph::startGlobalProfiling();
        CHECK(atg::Graph::isGlobalProfilingEnabled());
        CHECK(g.isProfilingActive());

        CHECK(g.value(r) == 2);
        g.markProfile("frame-1");
        auto snap = g.profileSnapshot();
        CHECK(!snap.attributes.empty());
        CHECK(snap.marks.size() == 1);
        CHECK(snap.marks[0].label == "frame-1");

        g.resetProfile();
        CHECK(g.profileSnapshot().marks.empty());
        CHECK(g.profileSnapshot().attributes.empty());

        atg::Graph::resetGlobalProfile();
        atg::Graph::stopGlobalProfiling();
        CHECK(!atg::Graph::isGlobalProfilingEnabled());
    }

    return 0;
}
