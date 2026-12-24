// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  shown_parts.cpp
//
// Offsets and indirects show the value of their source where it is: they keep nothing of it, also when it holds
// references, and only what they show counts for those who read them.
#include "atomicgraph/atg_c.h"
#include "rules/context.h"
#include "tests/check.h"
#include <memory>
#include <vector>

using namespace atg;

namespace {
using Shared = std::shared_ptr<int>;
struct Three {
    int x, y, z;
    bool operator==(const Three&) const = default;
};

/// What the source lets go of is gone at once, whoever saw it through an indirect.
void indirectsKeepNothing() {
    Graph g;
    auto value = std::make_shared<int>(1);
    const auto source = g.input<Shared>(g.root(), value);
    const auto view = g.indirect(g.root(), source), viewOfView = g.indirect(g.root(), view);
    int runs = 0;
    const auto reader = g.rule<int>(g.root(), [&, viewOfView](Context& c) -> RuleTask {
        ++runs;
        co_return *co_await c.read(viewOfView);
    });
    CHECK(g.value(reader) == 1);
    const std::weak_ptr<int> first = value;
    value.reset();
    CHECK(first.use_count() == 1);
    g.set(source, std::make_shared<int>(2));
    CHECK(first.expired());
    CHECK(g.value(reader) == 2 && runs == 2);
}

/// Nobody hears that the old value is gone before the views show the new one.
void theNewValueIsThereWhenTheOldOneGoes() {
    Graph g;
    const auto other = g.input<Shared>(g.root(), nullptr);
    const auto source = g.input<Shared>(g.root(), nullptr);
    const auto view = g.indirect(g.root(), source);
    int seen = 0;
    CHECK(!g.value(view));
    g.set(source, Shared(new int(1), [&](int* p) { delete p; seen = *g.value(view); }));
    g.set(source, std::make_shared<int>(2));
    CHECK(seen == 2);
    (void)other;
}

/// A chain of views is as long as anybody wants, and it is walked without going deeper into the native stack.
void longChains() {
    Graph g;
    const auto source = g.input<Three>(g.root(), {1, 2, 3});
    auto view = g.indirect(g.root(), source);
    for (int i = 0; i < 20'000; ++i) view = g.indirect(g.root(), view);
    const auto y = g.offset<Three, int>(g.root(), view, offsetof(Three, y));
    int runs = 0;
    const auto reader = g.rule<int>(g.root(), [&, y](Context& c) -> RuleTask { ++runs; co_return co_await c.read(y); });
    CHECK(g.value(reader) == 2);
    g.set(source, {4, 2, 3});
    CHECK(g.value(reader) == 2 && runs == 1);
    g.set(source, {4, 5, 3});
    CHECK(g.value(reader) == 5 && runs == 2);
}

/// What changes and comes back between two reads changed all the same, and a part that nobody read is no news.
void whatCounts() {
    Graph g;
    const auto source = g.input<Three>(g.root(), {1, 2, 3});
    const auto x = g.offset<Three, int>(g.root(), source, offsetof(Three, x));
    const auto y = g.offset<Three, int>(g.root(), source, offsetof(Three, y));
    const auto other = g.input<int>(g.root(), 0);
    int runs = 0;
    const auto reader = g.rule<int>(g.root(), [&, x, other](Context& c) -> RuleTask {
        ++runs;
        const int a = co_await c.read(x), b = co_await c.read(other);
        co_return a + b;
    });
    CHECK(g.value(reader) == 1 && runs == 1);
    g.set(source, {9, 2, 3});
    g.set(source, {1, 2, 3});
    CHECK(g.value(reader) == 1 && runs == 2);
    // `y` changed before it is an input of the rule, and only `z` does afterwards.
    g.set(source, {1, 7, 3});
    CHECK(g.value(reader) == 1 && runs == 2);
    g.addInput(reader.id, y.id, true);
    g.set(source, {1, 7, 4});
    CHECK(g.value(reader) == 1 && runs == 2);
    g.set(source, {1, 8, 4});
    CHECK(g.value(reader) == 1 && runs == 3);
}

/// An input that is invalidated by hand counts as changed for all that is seen of it, also when it is the same.
void invalidatedByHand() {
    Graph g;
    const auto source = g.input<Three>(g.root(), {1, 2, 3});
    const auto view = g.indirect(g.root(), source);
    const auto y = g.offset<Three, int>(g.root(), source, offsetof(Three, y));
    const auto yOfView = g.offset<Three, int>(g.root(), view, offsetof(Three, y));
    int runs = 0;
    const auto count = [&](auto seen) {
        return g.rule<int>(g.root(), [&runs, seen](Context& c) -> RuleTask {
            ++runs;
            (void)co_await c.read(seen);
            co_return 0;
        });
    };
    const auto readers = {count(view), count(y), count(yOfView)};
    const auto readAll = [&] { for (const auto reader : readers) CHECK(g.value(reader) == 0); };
    readAll();
    CHECK(runs == 3);
    g.invalidateValue(source.id);
    readAll();
    CHECK(runs == 6);
    // Reading it from outside in between is not seeing it for the rules.
    g.invalidateValue(source.id);
    CHECK(g.value(y) == 2 && g.value(yOfView) == 2 && g.value(view).x == 1);
    readAll();
    CHECK(runs == 9);
    readAll();
    CHECK(runs == 9);
}

// MARK: The C ABI, whose values may hold references

/// A value that counts how many there are of each of the things it holds.
struct Counted {
    std::int64_t n;
    int* first;
    int* second;
};
void copyCounted(void* dst, const void* src, void*) {
    auto& value = *new (dst) Counted(*static_cast<const Counted*>(src));
    if (value.first) ++*value.first;
    if (value.second) ++*value.second;
}
void endCounted(void* ptr, void*) {
    auto& value = *static_cast<Counted*>(ptr);
    if (value.first) --*value.first;
    if (value.second) --*value.second;
}
void copyReference(void* dst, const void* src, void*) {
    auto* count = *new (dst) int*(*static_cast<int* const*>(src));
    if (count) ++*count;
}
void endReference(void* ptr, void*) {
    if (auto* count = *static_cast<int**>(ptr)) --*count;
}

struct Asked {
    std::size_t offset, size;
    atg_compare_mode_t mode;
    bool operator==(const Asked&) const = default;
};
struct Comparisons {
    std::vector<Asked> asked;
    /// The bytes of `n` from here on count for nothing.
    bool ignoresN = false;
};
bool equalCounted(const void* lhs, const void* rhs, atg_compare_mode_t, void*) {
    return std::memcmp(lhs, rhs, sizeof(Counted)) == 0;
}
bool equalInRange(const void* lhs, const void* rhs, size_t offset, size_t size, atg_compare_mode_t mode, void* ctx) {
    auto& comparisons = *static_cast<Comparisons*>(ctx);
    comparisons.asked.push_back({offset, size, mode});
    if (comparisons.ignoresN && offset == 0) return true;
    return std::memcmp(static_cast<const char*>(lhs) + offset, static_cast<const char*>(rhs) + offset, size) == 0;
}

struct Types {
    atg_type_id_t whole = 0, reference = 0, number = 0;
};
Types registerTypes(atg_graph_t* g, Comparisons* comparisons) {
    Types types;
    atg_type_desc_t whole{};
    whole.struct_size = sizeof(whole);
    whole.size = sizeof(Counted); whole.align = alignof(Counted);
    whole.copy_init = copyCounted; whole.destroy = endCounted;
    whole.equal_in_mode = equalCounted;
    whole.equal_in_range = comparisons ? equalInRange : nullptr;
    whole.type_ctx = comparisons;
    CHECK(atg_type_register(g, &whole, &types.whole) == ATG_OK);
    atg_type_desc_t reference{};
    reference.struct_size = sizeof(reference);
    reference.size = sizeof(int*); reference.align = alignof(int*);
    reference.copy_init = copyReference; reference.destroy = endReference;
    CHECK(atg_type_register(g, &reference, &types.reference) == ATG_OK);
    atg_type_desc_t number{};
    // The version of the ABI before `equal_in_range` is as good.
    number.struct_size = offsetof(atg_type_desc_t, equal_in_range);
    number.size = 8; number.align = 8; number.flags = ATG_TYPE_FLAG_POD;
    CHECK(atg_type_register(g, &number, &types.number) == ATG_OK);
    return types;
}

struct Reads {
    atg_attr_id_t from;
    atg_type_id_t type, number;
    int runs = 0;
};
atg_attr_id_t readerOf(atg_graph_t* g, atg_subgraph_id_t owner, Reads& reads) {
    atg_rule_desc_t rule{};
    rule.struct_size = sizeof(rule);
    rule.value_type = reads.number; rule.compare_mode = ATG_COMPARE_BITWISE;
    rule.eval = [](atg_eval_ctx_t* ctx, void* raw) {
        auto& reads = *static_cast<Reads*>(raw);
        ++reads.runs;
        const void* value = nullptr;
        CHECK(atg_eval_borrow(ctx, reads.from, reads.type, &value) == ATG_OK);
        const std::int64_t out = reads.runs;
        CHECK(atg_eval_set_output(ctx, &out) == ATG_OK);
    };
    rule.rule_ctx = &reads;
    atg_attr_id_t reader = 0;
    CHECK(atg_attr_create_rule(g, owner, &rule, &reader) == ATG_OK);
    return reader;
}
void run(atg_graph_t* g, const Reads& reads, atg_attr_id_t reader) {
    std::int64_t out = 0;
    CHECK(atg_attr_get_value(g, reader, reads.number, &out) == ATG_OK);
}

void partsWithReferences() {
    int one = 0, two = 0, three = 0;
    atg_graph_t* g = nullptr;
    CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = 0;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    const auto types = registerTypes(g, nullptr);
    atg_attr_id_t source = 0, second = 0, nested = 0, again = 0, view = 0, bad = 0;
    Counted value{1, &one, &two};
    CHECK(atg_attr_create_input(g, root, types.whole, ATG_COMPARE_EQUATABLE_ALWAYS, &value, &source) == ATG_OK);
    CHECK(one == 1 && two == 1);
    CHECK(atg_attr_create_offset(g, root, source, types.reference, offsetof(Counted, second), ATG_COMPARE_AS_WHOLE,
                                 &second) == ATG_OK);
    // All of a view is the view itself, and all of a value is a view of it.
    CHECK(atg_attr_create_offset(g, root, second, types.reference, 0, ATG_COMPARE_AS_WHOLE, &again) == ATG_OK);
    CHECK(again == second);
    CHECK(atg_attr_create_offset(g, root, source, types.whole, 0, ATG_COMPARE_AS_WHOLE, &nested) == ATG_OK);
    CHECK(nested != source);
    CHECK(atg_attr_create_offset(g, root, source, types.whole, 8, ATG_COMPARE_AS_WHOLE, &bad) == ATG_ERR_OUT_OF_RANGE);
    CHECK(atg_attr_create_indirect(g, second, second, sizeof(int*), &bad) != ATG_OK);
    CHECK(atg_attr_create_indirect(g, root, second, sizeof(int*), &view) == ATG_OK);

    // Reading gives a copy to whoever asks, and leaves nothing here.
    int* read = nullptr;
    for (const auto part : {second, view}) {
        CHECK(atg_attr_get_value(g, part, types.reference, &read) == ATG_OK);
        CHECK(read == &two && two == 2 && one == 1);
        endReference(&read, nullptr);
        CHECK(two == 1);
    }
    Reads reads{view, types.reference, types.number};
    const auto reader = readerOf(g, root, reads);
    run(g, reads, reader);
    CHECK(two == 1);
    value = {2, &one, &three};
    bool changed = false;
    CHECK(atg_attr_set_value(g, source, types.whole, &value, &changed) == ATG_OK && changed);
    CHECK(one == 1 && two == 0 && three == 1);
    run(g, reads, reader);
    CHECK(reads.runs == 2);
    value.n = 3;
    CHECK(atg_attr_set_value(g, source, types.whole, &value, &changed) == ATG_OK && changed);
    run(g, reads, reader);
    CHECK(reads.runs == 2);
    CHECK(atg_attr_set_value(g, second, types.reference, &value.first, &changed) == ATG_ERR_INVALID_HANDLE);
    atg_graph_destroy(g);
    CHECK(one == 0 && three == 0);
}

/// The type of the whole says whether a part of it changed, with the place of the part in the whole and its mode.
void partsAreComparedAsTheWhole() {
    Comparisons comparisons;
    int one = 0, two = 0;
    atg_graph_t* g = nullptr;
    CHECK(atg_graph_create(&g) == ATG_OK);
    atg_subgraph_id_t root = 0;
    CHECK(atg_graph_root_subgraph(g, &root) == ATG_OK);
    const auto types = registerTypes(g, &comparisons);
    Counted value{1, &one, &two};
    atg_attr_id_t source = 0, view = 0, number = 0, byItself = 0, second = 0;
    CHECK(atg_attr_create_input(g, root, types.whole, ATG_COMPARE_INDIRECT, &value, &source) == ATG_OK);
    CHECK(atg_attr_create_indirect(g, root, source, sizeof(Counted), &view) == ATG_OK);
    CHECK(atg_attr_create_offset(g, root, view, types.number, 0, ATG_COMPARE_AS_WHOLE, &number) == ATG_OK);
    CHECK(atg_attr_create_offset(g, root, source, types.number, 0, ATG_COMPARE_BITWISE, &byItself) == ATG_OK);
    CHECK(atg_attr_create_offset(g, root, view, types.reference, 16, ATG_COMPARE_AS_WHOLE, &second) == ATG_OK);
    Reads ofNumber{number, types.number, types.number}, ofItself{byItself, types.number, types.number},
        ofSecond{second, types.reference, types.number};
    const auto a = readerOf(g, root, ofNumber), b = readerOf(g, root, ofItself), c = readerOf(g, root, ofSecond);
    const auto runAll = [&] { run(g, ofNumber, a); run(g, ofItself, b); run(g, ofSecond, c); };
    runAll();
    CHECK(comparisons.asked.empty());
    comparisons.ignoresN = true;
    value.n = 2;
    bool changed = false;
    CHECK(atg_attr_set_value(g, source, types.whole, &value, &changed) == ATG_OK && changed);
    CHECK(comparisons.asked.size() == 2);
    for (const Asked& asked : {Asked{0, 8, ATG_COMPARE_INDIRECT}, Asked{16, 8, ATG_COMPARE_INDIRECT}})
        CHECK(std::find(comparisons.asked.begin(), comparisons.asked.end(), asked) != comparisons.asked.end());
    runAll();
    CHECK(ofNumber.runs == 1 && ofItself.runs == 2 && ofSecond.runs == 1);
    atg_graph_destroy(g);
}
} // namespace

int main() {
    indirectsKeepNothing();
    theNewValueIsThereWhenTheOldOneGoes();
    longChains();
    whatCounts();
    invalidatedByHand();
    partsWithReferences();
    partsAreComparedAsTheWhole();
}
