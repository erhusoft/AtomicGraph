// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  main_thread_handler.cpp
//
// The handler of the main thread is asked once for each read, when the first rule that needs that thread is about to run.
// And what the state of an attribute says while its rule runs, and after it is invalidated by hand.
#include "rules/context.h"
#include "tests/check.h"
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

using namespace atg;

namespace {
struct Fixture {
    Graph g;
    std::vector<std::string> log;
    std::uint64_t counted = 0;

    Attribute<int> rule(const char* name, Attribute<int> from, bool main) {
        auto made = g.rule<int>(g.root(), [=, this](Context& c) -> RuleTask {
            const int v = co_await c.read(from);
            log.push_back(name);
            co_return v;
        });
        if (main) g.requireMainThread(made.id, true);
        return made;
    }
    /// Reads under a handler, and checks what happened and how many times the main thread was needed.
    void read(Attribute<int> attribute, int value, std::vector<std::string> expected, std::uint64_t times) {
        log.clear();
        g.withMainThreadHandler([this](const std::function<void()>& run) {
            log.push_back("asked");
            run();
            run(); // the second time there is nothing left to do
            log.push_back("done");
        }, [&] { CHECK(g.value(attribute) == value); });
        CHECK(log == expected);
        CHECK(g.mainUpdates() - counted == times);
        counted = g.mainUpdates();
        g.verify();
    }
};

void askedByWhoNeedsIt() {
    Fixture f;
    const auto a = f.g.input<int>(f.g.root(), 1), b = f.g.input<int>(f.g.root(), 1);
    const auto anywhere = f.rule("anywhere", a, false), main = f.rule("main", anywhere, true), after = f.rule("after", main, false);
    f.read(anywhere, 1, {"anywhere"}, 0);
    f.read(after, 1, {"asked", "main", "done", "after"}, 2); // it only waits for what it reads
    f.g.set(a, 2);
    // What is out of date because of nothing that needs the main thread does not ask for it.
    f.read(anywhere, 2, {"anywhere"}, 0);
    f.read(after, 2, {"asked", "main", "after", "done"}, 2);
    f.read(after, 2, {}, 0);
    // Nor does a rule that needs it, if in the end it does not have to run.
    const auto half = f.g.rule<int>(f.g.root(), [b](Context& c) -> RuleTask { co_return co_await c.read(b) / 10; });
    const auto quiet = f.rule("quiet", half, true);
    f.read(quiet, 0, {"asked", "quiet", "done"}, 2);
    f.g.set(b, 2);
    f.read(quiet, 0, {}, 1);
    // An input never asks.
    f.g.invalidateValue(b.id);
    f.read(b, 2, {}, 0);
}

void whatAViewDependsOnIsApart() {
    Fixture f;
    const auto a = f.g.input<int>(f.g.root(), 1);
    const auto x = f.rule("x", a, true), d = f.rule("d", a, true);
    const auto view = f.g.indirect(f.g.root(), x);
    f.g.setDependency(view.id, d.id);
    const auto reader = f.rule("reader", view, false);
    f.read(view, 1, {"asked", "d", "done", "asked", "x", "done"}, 4);
    f.g.set(a, 2);
    f.g.value(reader);
    f.counted = f.g.mainUpdates();
    f.g.set(a, 3);
    f.read(reader, 3, {"asked", "d", "x", "reader", "done"}, 2);
}

void aHandlerThatFails() {
    Fixture f;
    const auto a = f.g.input<int>(f.g.root(), 1);
    const auto main = f.rule("main", a, true);
    int asked = 0;
    const auto fails = [&](const std::function<void(const std::function<void()>&)>& handler) {
        rejects([&] { f.g.withMainThreadHandler([&](const std::function<void()>& run) { ++asked; handler(run); }, [&] { f.g.value(main); }); });
    };
    fails([](const auto&) {});
    fails([](const auto&) { throw std::runtime_error("no"); });
    fails([](const auto& run) { run(); throw std::runtime_error("late"); });
    CHECK(asked == 3 && !f.g.isUpdating());
    f.g.set(a, 2);
    f.counted = f.g.mainUpdates();
    f.read(main, 2, {"asked", "main", "done"}, 2);
}

/// What the handler reads while a rule waits is recorded as an input of that rule (matching AttributeGraph).
void whatTheHandlerDoes() {
    Fixture f;
    const auto a = f.g.input<int>(f.g.root(), 1), b = f.g.input<int>(f.g.root(), 1);
    const auto main = f.rule("main", a, true), other = f.rule("other", b, true);
    f.g.withMainThreadHandler([&](const std::function<void()>& run) {
        CHECK(f.g.value(other) == 1);
        f.g.set(b, 2);
        run();
        CHECK(f.g.value(other) == 2 && f.g.value(main) == 1);
        f.g.set(b, 3);
    }, [&] { CHECK(f.g.value(main) == 1); });
    CHECK((f.log == std::vector<std::string>{"other", "other", "main"}));
    CHECK(hasFlag(f.g.valueState(main.id), ValueState::dirty) && hasFlag(f.g.valueState(other.id), ValueState::dirty));
    f.g.verify();
}

ValueState only(Graph& g, Id id) {
    return static_cast<ValueState>(static_cast<std::uint8_t>(g.valueState(id))
        & (static_cast<std::uint8_t>(ValueState::updating) | static_cast<std::uint8_t>(ValueState::selfModified)
           | static_cast<std::uint8_t>(ValueState::dirty)));
}

void stateOfWhatRuns() {
    Graph g;
    const auto a = g.input<int>(g.root(), 1);
    Attribute<int> inner, outer;
    bool stop = false;
    std::vector<ValueState> seen;
    inner = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        seen = {only(g, inner.id), only(g, outer.id)};
        if (stop) g.cancelUpdate();
        co_return co_await c.read(a);
    });
    outer = g.rule<int>(g.root(), [&](Context& c) -> RuleTask { co_return co_await c.read(inner); });
    const auto running = ValueState::dirty | ValueState::updating;
    CHECK(g.value(outer) == 1);
    CHECK((seen == std::vector<ValueState>{running, running}));
    CHECK(only(g, inner.id) == ValueState::none && only(g, outer.id) == ValueState::none);

    // Invalidated by hand, until it ends up to date.
    g.invalidateValue(inner.id);
    CHECK(only(g, inner.id) == (ValueState::dirty | ValueState::selfModified) && only(g, outer.id) == ValueState::dirty);
    stop = true;
    g.value(outer);
    CHECK(only(g, inner.id) == (ValueState::dirty | ValueState::selfModified));
    stop = false;
    g.value(outer);
    CHECK(only(g, inner.id) == ValueState::none);
    g.invalidateAllValues();
    CHECK(only(g, inner.id) == ValueState::dirty);
}

/// Only who reads an input is out of date after it is invalidated.
void inputsAreNeverOutOfDate() {
    Graph g;
    const auto a = g.input<int>(g.root(), 1);
    g.setFlags(a.id, 1);
    int runs = 0;
    Attribute<int> r = g.rule<int>(g.root(), [&](Context& c) -> RuleTask { ++runs; co_return co_await c.read(a); });
    CHECK(g.value(r) == 1);
    const auto updates = g.counter(CounterQueryType::updates), transactions = g.counter(CounterQueryType::transactions);
    g.invalidateValue(a.id);
    CHECK(only(g, a.id) == ValueState::none && only(g, r.id) == ValueState::dirty && !g.isDirtySubgraph(g.root(), 1));
    CHECK(g.value(a) == 1);
    CHECK(g.counter(CounterQueryType::updates) == updates && g.counter(CounterQueryType::transactions) == transactions);
    CHECK(g.value(r) == 1 && runs == 2);

    // Invalidated while a rule that has read it runs: that rule ends up to date.
    const auto other = g.rule<int>(g.root(), [&](Context& c) -> RuleTask {
        const int v = co_await c.read(a);
        g.invalidateValue(a.id);
        co_return v;
    });
    CHECK(g.value(other) == 1);
    CHECK(only(g, a.id) == ValueState::none);
    g.verify();
}

/// Whether a value may have references for the main thread goes to who reads it, but for a rule that is as good anywhere.
void referencesOfTheMainThread() {
    using Box = std::shared_ptr<int>;
    Graph g;
    const auto a = g.input<int>(g.root(), 1);
    const auto main = g.rule<Box>(g.root(), [a](Context& c) -> RuleTask { co_return std::make_shared<int>(co_await c.read(a)); });
    g.requireMainThread(main.id, true);
    const auto copy = [&](bool async) {
        const auto made = g.rule<Box>(g.root(), [main](Context& c) -> RuleTask { co_return co_await c.read(main); });
        if (async) g.setAsync(made.id);
        CHECK(*g.value(made) == 1);
        return hasFlag(g.valueState(made.id), ValueState::mainRef);
    };
    CHECK(hasFlag(g.valueState(main.id), ValueState::mainRef));
    CHECK(copy(false) && !copy(true));
}

/// A view that moves to what needs the main thread says so to who reads it.
void aViewThatMoves() {
    Fixture f;
    const auto a = f.g.input<int>(f.g.root(), 1);
    const auto x = f.rule("x", a, false), y = f.rule("y", a, true);
    const auto view = f.g.indirect(f.g.root(), x);
    const auto reader = f.rule("reader", view, false);
    CHECK(f.g.value(reader) == 1 && f.g.value(y) == 1);
    f.g.setSource(view.id, y.id);
    CHECK(hasFlag(f.g.valueState(reader.id), ValueState::mainThread));
    CHECK(f.g.value(reader) == 1);
    f.g.setSource(view.id, x.id);
    CHECK(hasFlag(f.g.valueState(reader.id), ValueState::dirty) && !hasFlag(f.g.valueState(reader.id), ValueState::mainThread));
}
} // namespace

int main() {
    askedByWhoNeedsIt();
    whatAViewDependsOnIsApart();
    aHandlerThatFails();
    whatTheHandlerDoes();
    stateOfWhatRuns();
    inputsAreNeverOutOfDate();
    referencesOfTheMainThread();
    aViewThatMoves();
}
