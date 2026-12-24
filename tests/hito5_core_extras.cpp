#include "rules/context.h"
#include "tests/check.h"
#include <chrono>
#include <cmath>
#include <cstddef>

struct Vec2 {
    int x = 0;
    int y = 0;
    bool operator==(const Vec2&) const = default;
};

int main() {
    using namespace atg;
    using Clock = std::chrono::steady_clock;

    // 1. Deadline + cancelUpdateIfNeeded + trace events
    {
        Graph g;
        TraceRecorder rec;
        g.addTrace(rec.callback());

        CHECK(!g.hasDeadlinePassed());
        rejects([&] { g.cancelUpdateIfNeeded(); });

        auto src = g.input<int>(g.root(), 1);
        auto past = Clock::now() - std::chrono::milliseconds(10);
        auto future = Clock::now() + std::chrono::seconds(60);

        bool wasCancelled = false;
        auto r = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
            auto v = co_await c.read(src);
            g.cancelUpdateIfNeeded();
            wasCancelled = g.updateWasCancelled();
            co_return v * 2;
        });

        g.withDeadline(future, [&] {
            CHECK(!g.hasDeadlinePassed());
            CHECK(g.value(r) == 2);
            CHECK(!wasCancelled);
        });

        g.set(src, 2);
        g.withDeadline(past, [&] {
            CHECK(g.hasDeadlinePassed());
            CHECK(g.value(r) == 4);
            CHECK(wasCancelled);
            CHECK(g.isDirty(r.id)); // cancelled frame stays dirty
        });

        bool sawSet = false, sawPassed = false;
        for (auto& e : rec.events()) {
            if (e.kind == TraceEventKind::setDeadline) sawSet = true;
            if (e.kind == TraceEventKind::passedDeadline) sawPassed = true;
        }
        CHECK(sawSet && sawPassed);
        g.verify();
    }

    // 2. MainThreadHandler + mainUpdates + deferred invalidation
    {
        Graph g;
        auto sg = g.makeSubgraph();
        auto a = g.input<int>(sg, 3);
        auto b = g.rule<int>(sg, [a](Context& c) -> RuleTask {
            co_return (co_await c.read(a)) + 1;
        });

        g.requireMainThread(b.id, true);
        int handlerCalls = 0;
        g.withMainThreadHandler([&](const std::function<void()>& run) {
            ++handlerCalls;
            run();
        }, [&] {
            CHECK(g.value(b) == 4);
            CHECK(handlerCalls == 1);
            // Clean read does not call handler
            CHECK(g.value(b) == 4);
            CHECK(handlerCalls == 1);
            // Invalidation inside handler scope is deferred
            g.invalidate(sg);
            CHECK(g.isLive(sg));
        });
        // Still deferred after handler scope ends until explicit flush/update
        CHECK(g.isLive(sg));
        g.flushInvalidations();
        CHECK(!g.isLive(sg));
        CHECK(g.mainUpdates() == 2); // the update, and the handler that was asked

        // Handler that fails to execute closure throws
        auto c = g.input<int>(g.root(), 1);
        auto d = g.rule<int>(g.root(), [c](Context& ctx) -> RuleTask {
            co_return (co_await ctx.read(c)) + 1;
        });
        g.requireMainThread(d.id, true);
        rejects([&] {
            g.withMainThreadHandler([](const std::function<void()>&) {}, [&] {
                (void)g.value(d);
            });
        });
        g.verify();
    }

    // 3. AnyAttribute, AnyWeakAttribute, AnyOptionalAttribute, PointerOffset
    {
        Graph g;
        auto sg = g.makeSubgraph();
        auto v = g.input<Vec2>(sg, Vec2{10, 20});
        auto yOff = g.offset(sg, v, PointerOffset<Vec2, int>(offsetof(Vec2, y)));
        CHECK(g.value(yOff) == 20);

        AnyAttribute anyV{v};
        AnyWeakAttribute weakV{anyV};
        AnyOptionalAttribute optV{anyV};
        CHECK(anyV.typed<Vec2>() == v);
        CHECK(g.valueType(anyV) == typeid(Vec2));
        CHECK(g.resolve(weakV).has_value());
        CHECK(optV.attribute->id == v.id);

        g.verify();
        g.invalidate(sg);
        CHECK(!g.resolve(weakV).has_value());
        g.verify();
    }

    // 4. ComparisonMode, custom comparator, prefetchValue, onValueChanged
    {
        Graph g;
        auto sg = g.makeSubgraph();
        auto raw = g.input<double>(sg, 1.0);
        g.setComparator(raw, [](double a, double b) { return std::abs(a - b) < 0.05; });

        int obsFired = 0;
        auto obsId = g.onValueChanged(raw.id, [&] { ++obsFired; });

        int downstreamRuns = 0;
        auto derived = g.rule<double>(sg, [&](Context& c) -> RuleTask {
            ++downstreamRuns;
            co_return (co_await c.read(raw)) * 10.0;
        });

        g.prefetchValue(derived.id);
        CHECK(g.hasValue(derived.id));
        CHECK(downstreamRuns == 1);

        // Within tolerance -> cut, observer does not fire, derived stays clean
        g.set(raw, 1.02);
        CHECK(obsFired == 0);
        CHECK(!g.isDirty(derived.id));

        // Outside tolerance -> commits, observer fires, derived re-evaluates
        g.set(raw, 1.2);
        CHECK(obsFired == 1);
        CHECK(g.isDirty(derived.id));
        CHECK(g.value(derived) == 12.0);
        CHECK(downstreamRuns == 2);

        g.removeValueObserver(raw.id, obsId);
        g.set(raw, 2.0);
        CHECK(obsFired == 1);

        // Bitwise comparison mode on POD
        auto pod = g.input<Vec2>(sg, Vec2{1, 2});
        g.setComparisonMode(pod, ComparisonMode::bitwise);
        auto vBefore = g.version(pod.id);
        g.set(pod, Vec2{1, 2});
        CHECK(g.version(pod.id) == vBefore);
        g.set(pod, Vec2{1, 3});
        CHECK(g.version(pod.id) == vBefore + 1);

        g.verify();
    }
}
