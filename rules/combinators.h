#pragma once
#include "rules/context.h"
#include <type_traits>
namespace atg {
template<class T>
Attribute<T> Graph::external(Id owner, Layout body, Layout valueLayout) {
    auto id = createNode(owner, body, valueLayout, false);
    auto& n = node(id);
    n.type = typeid(T);
    n.valueLayout = valueLayout;
    n.dirty = true;
    n.force = true;
    n.needsInitialUpdate = true;
    n.reused = false;
    n.equal = [](const std::any& a, const std::any& b) {
        return std::any_cast<const T&>(a) == std::any_cast<const T&>(b);
    };
    return {id};
}

template<class T>
Attribute<T> Graph::external(Layout body, Layout valueLayout) {
    return external<T>(requireCurrentSubgraph(), body, valueLayout);
}

template<class Root, class Member>
Attribute<Member> Graph::focus(Id owner, Attribute<Root> root, Member Root::* member) {
    node(root.id);
    return rule<Member>(owner, [root, member](Context& c) -> RuleTask {
        auto val = co_await c.read(root);
        co_return val.*member;
    });
}

template<class Root, class Member>
Attribute<Member> Graph::focus(Attribute<Root> root, Member Root::* member) {
    return focus<Root, Member>(requireCurrentSubgraph(), root, member);
}

template<class Root, class F>
auto Graph::focus(Id owner, Attribute<Root> root, F projection)
    -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Root&>>> {
    using Value = std::remove_cvref_t<std::invoke_result_t<F&, const Root&>>;
    node(root.id);
    return rule<Value>(owner, [root, proj = std::move(projection)](Context& c) -> RuleTask {
        auto val = co_await c.read(root);
        co_return proj(val);
    });
}

template<class Root, class F>
auto Graph::focus(Attribute<Root> root, F projection)
    -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Root&>>> {
    return focus<Root>(requireCurrentSubgraph(), root, std::move(projection));
}

template<class Source, class F>
auto Graph::map(Id owner, Attribute<Source> arg, F transform)
    -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Source&>>> {
    using Value = std::remove_cvref_t<std::invoke_result_t<F&, const Source&>>;
    node(arg.id);
    return rule<Value>(owner, [arg, fn = std::move(transform)](Context& c) -> RuleTask {
        auto val = co_await c.read(arg);
        co_return fn(val);
    });
}

template<class Source, class F>
auto Graph::map(Attribute<Source> arg, F transform)
    -> Attribute<std::remove_cvref_t<std::invoke_result_t<F&, const Source&>>> {
    return map<Source>(requireCurrentSubgraph(), arg, std::move(transform));
}
}
