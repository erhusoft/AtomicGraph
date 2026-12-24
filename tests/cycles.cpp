#include "rules/context.h"
#include "tests/check.h"
#include <string>
// Rules that need themselves: the evaluation goes on with the value there is, or runs the rule again.
// With `trapped` it checks what ATG_TRAP_CYCLES does, which the environment has to say from the start.
int main(int count, char** arguments) {
    using namespace atg;
    Graph g;
    auto root = g.root();
    auto on = g.input<bool>(root, false);
    int runs = 0;
    Attribute<int> p, q;
    p = g.rule<int>(root, [&](Context& c) -> RuleTask {
        ++runs;
        co_return (co_await c.read(on)) ? (co_await c.read(q)) + 1 : 100;
    });
    q = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(p)) + 1; });
    CHECK(g.value(q) == 101);
    g.set(on, true);
    if (count > 1 && std::string(arguments[1]) == "trapped") {
        rejects([&] { g.value(q); });
        g.set(on, false);
        CHECK(g.value(q) == 101);
        return 0;
    }
    // `p` takes the value that `q` had, and `q` takes the new one of `p`.
    CHECK(g.value(q) == 103 && g.value(p) == 102);
    CHECK(!g.isDirty(p.id) && !g.isDirty(q.id));
    runs = 0;
    CHECK(g.value(q) == 103 && runs == 0);
    g.set(on, false);
    CHECK(g.value(q) == 101 && g.value(p) == 100);
    g.verify();

    // Without a value, a rule runs again inside its own run. What the inner run reads is what stays.
    auto a = g.input<int>(root, 1), b = g.input<int>(root, 1);
    int times = 0;
    Attribute<int> r, s;
    r = g.rule<int>(root, [&](Context& c) -> RuleTask {
        if (++times == 2) co_return co_await c.read(b);
        const int before = co_await c.read(a);
        co_return before + co_await c.read(s);
    });
    s = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(r)) * 10; });
    CHECK(g.value(r) == 11 && g.value(s) == 10 && times == 2);
    CHECK(g.inputs(r.id).empty());
    g.verify();

    // It does so a few times, and then it is an error. The graph can be used after it.
    int endless = 0;
    Attribute<int> t, u;
    t = g.rule<int>(root, [&](Context& c) -> RuleTask { ++endless; co_return co_await c.read(u); });
    u = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(t); });
    rejects([&] { g.value(t); });
    CHECK(endless == 3);
    CHECK(g.value(q) == 101);
    rejects([&] { g.value(u); });
    CHECK(endless == 6);

    // Through views: an indirect that ends up following who reads it, and a part of a value.
    auto plain = g.input<int>(root, 50);
    auto indirect = g.indirect(root, plain);
    auto first = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(indirect)) + co_await c.read(a); });
    auto second = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return (co_await c.read(first)) * 2; });
    CHECK(g.value(second) == 102);
    g.setSource(indirect.id, second.id);
    CHECK(g.value(second) == 206 && g.value(indirect) == 206 && g.value(first) == 103);
    auto other = g.indirect(root, indirect);
    rejects([&] { g.setSource(indirect.id, other.id); }); // Only views, which have no value to go on with.
    g.setSource(indirect.id, plain.id);
    CHECK(g.value(second) == 102);
    g.verify();

    struct Pair { int x, y; bool operator==(const Pair&) const = default; };
    Attribute<int> part;
    auto reader = g.rule<int>(root, [&](Context& c) -> RuleTask {
        co_return (co_await c.read(a)) > 1 ? (co_await c.read(part)) + 1 : 5;
    });
    auto pair = g.rule<Pair>(root, [&](Context& c) -> RuleTask {
        const int v = co_await c.read(reader);
        co_return Pair{v, v + 1};
    });
    part = g.offset<Pair, int>(root, pair, sizeof(int));
    CHECK(g.value(part) == 6);
    g.set(a, 2);
    CHECK(g.value(part) == 8 && g.value(reader) == 7);
    g.verify();

    // What a cancelled run did not read is still an input, so that it runs again.
    bool cancels = false;
    auto stopped = g.rule<int>(root, [&](Context& c) -> RuleTask {
        if (cancels) { g.cancelUpdate(); co_return 5; }
        co_return co_await c.read(b);
    });
    CHECK(g.value(stopped) == 1);
    cancels = true;
    g.set(b, 2);
    CHECK(g.value(stopped) == 5);
    cancels = false;
    CHECK(g.value(stopped) == 2);

    // A rule that no longer reads something out of date stays so if anything was invalidated meanwhile, but changing the
    // body of a rule that was already out of date tells nothing new.
    for (bool already : {false, true}) {
        auto doomed = g.makeSubgraph(root);
        auto on = g.input<bool>(root, true);
        auto behind = g.rule<int>(doomed, [&](Context& c) -> RuleTask { co_return co_await c.read(a); });
        auto other = g.rule<int>(root, [&](Context& c) -> RuleTask { co_return co_await c.read(b); });
        auto leaves = g.rule<int>(root, [&, on](Context& c) -> RuleTask {
            if (co_await c.read(on)) co_return co_await c.read(behind);
            g.withoutUpdate([&] { g.mutateBody(other.id, [](std::any&) {}); });
            co_return 5;
        });
        g.value(leaves); g.value(other);
        const bool outer = g.beginDeferringInvalidation();
        g.invalidate(doomed); // So `behind` is not brought up to date before `leaves` runs.
        g.set(on, false); g.set(a, already ? 20 : 10);
        if (already) g.set(b, 3);
        CHECK(g.value(leaves) == 5 && g.isDirty(leaves.id) == !already);
        g.endDeferringInvalidation(outer);
    }
    g.verify();
}
