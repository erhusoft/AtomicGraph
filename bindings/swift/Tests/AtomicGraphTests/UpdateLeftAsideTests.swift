import CAtomicGraph
import Testing
@testable import AtomicGraph

/// What is done while an update is left aside or waits, or in the place of a rule that does not run.
struct UpdateLeftAsideTests {
    private struct Doing: Rule { let body: () -> Int; var value: Int { body() } }
    private struct Anywhere: Rule { let body: () -> Int; var value: Int { body() }; static var flags: Flags { [] } }

    private func isDirty<T>(_ attribute: Attribute<T>) -> Bool {
        var state: UInt8 = 0
        atgCheck(atg_attr_get_value_state(attribute.graph.handle, attribute.id, &state))
        return UInt32(state) & UInt32(ATG_VALUE_STATE_DIRTY.rawValue) != 0
    }

    @Test func cancellingReachesTheUpdateThatWasLeftAside() {
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }
        let rule = graph.makeRule(Doing {
            let value = input.value
            if value == 2 { Graph.withoutUpdate { Graph.cancelUpdate(); #expect(!Graph.updateWasCancelled) } }
            #expect(Graph.updateWasCancelled == (value == 2))
            return value
        })
        for value in 1...3 {
            input.value = value
            #expect(rule.value == value)
            #expect(isDirty(rule) == (value == 2))
        }
    }

    @Test func cancellingReachesTheUpdatesOfOtherGraphs() {
        let graph = Graph(), other = Graph()
        let input = other.rootSubgraph.apply { Attribute(value: 1) }, here = graph.rootSubgraph.apply { Attribute(value: 1) }
        let far = other.makeRule(Doing { let value = input.value; if value == 2 { Graph.cancelUpdate() }; return value })
        let rule = graph.makeRule(Doing { here.value + Graph.withoutUpdate { far.value } })
        for value in 1...3 {
            input.value = value
            here.value = value
            #expect(rule.value == value * 2)
            #expect(isDirty(rule) == (value == 2))
            #expect(isDirty(far) == (value == 2))
        }
    }

    @Test func aHandlerOfTheMainThreadCanCancel() {
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }
        var runs = 0
        let main = graph.makeRule(Doing { runs += 1; return input.value }), rule = graph.makeRule(Anywhere { main.value })
        #expect(rule.value == 1)
        for (value, cancels) in [(2, true), (2, false)] {
            input.value = value
            var asked = 0, read = 0
            graph.withMainThreadHandler({ run in
                asked += 1
                #expect(!Graph.updateWasCancelled)
                if cancels { Graph.cancelUpdate(); #expect(Graph.updateWasCancelled) }
                run()
                #expect(!Graph.updateWasCancelled)
            }, do: { read = rule.value })
            #expect(asked == 1)
            #expect(read == (cancels ? 1 : 2))
            #expect(isDirty(rule) == cancels)
        }
        #expect(runs == 2)
        #expect(!Graph.updateWasCancelled)
    }

    @Test func aHandlerAskedByARunningRuleCancelsItToo() {
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }
        let main = graph.makeRule(Doing { input.value })
        let rule = graph.makeRule(Anywhere { let value = main.value; #expect(Graph.updateWasCancelled); return value })
        graph.withMainThreadHandler({ run in run(); Graph.cancelUpdate(); #expect(Graph.updateWasCancelled) }, do: { #expect(rule.value == 1) })
        #expect(!isDirty(main))
        #expect(isDirty(rule))
    }

    @Test func thereIsNothingToCancelInAnUpdateCallback() {
        let graph = Graph()
        let rule = graph.makeRule(Doing { 1 })
        var updates = 0
        graph.currentContext.setUpdateCallback { updates += 1; Graph.cancelUpdate(); #expect(!Graph.updateWasCancelled) }
        graph.currentContext.setNeedsUpdate()
        #expect(rule.value == 1)
        #expect(updates == 1)
        #expect(!isDirty(rule))
    }

    @Test func whatIsReadInThePlaceOfARuleIsAnInputOfIt() {
        let graph = Graph()
        let (first, second) = graph.rootSubgraph.apply { (Attribute(value: 1), Attribute(value: 10)) }
        var runs = 0
        let rule = graph.makeRule(Doing { runs += 1; return first.value })
        #expect(rule.value == 1)
        for context in [AnyRuleContext(attribute: rule).update, RuleContext(graph: graph, attribute: rule).update] {
            context {
                #expect(Graph.isUpdating)
                #expect(second.value == 10)
                Graph.withoutUpdate { #expect(first.value == 1); second.value = 11 }
                #expect(!Graph.updateWasCancelled)
            }
            #expect(!Graph.isUpdating)
            #expect(isDirty(rule))
            #expect(rule.value == 1)
            second.value = 12
            _ = rule.value
            second.value = 10
            #expect(!isDirty(rule))
        }
        #expect(runs == 5)
    }

    @Test func whatIsReadInItsPlaceIsNotAnInputOfTheRunningRule() {
        let graph = Graph()
        let (first, second) = graph.rootSubgraph.apply { (Attribute(value: 1), Attribute(value: 10)) }
        let rule = graph.makeRule(Doing { first.value })
        #expect(rule.value == 1)
        var runs = 0
        let running = graph.makeRule(Doing {
            runs += 1
            var value = 0
            AnyRuleContext(attribute: rule).update { value = second.value }
            return value
        })
        #expect(running.value == 10)
        second.value = 20
        #expect(isDirty(rule) && !isDirty(running))
        #expect(running.value == 10)
        #expect(runs == 1)
    }

    @Test func aRuleCanAskForAPass() {
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }, subgraph = Subgraph(graph: graph)
        let inside = subgraph.apply { graph.makeRule(Doing { input.value }) }
        inside.setFlags(1, mask: 255)
        let other = graph.rootSubgraph.apply { Attribute(value: 1) }
        let rule = graph.makeRule(Doing { subgraph.update(flags: 1); return other.value })
        #expect(rule.value == 1)
        #expect(!isDirty(inside))
        input.value = 2
        #expect(isDirty(inside) && !isDirty(rule))
    }

    @Test func subgraphsCanHaveEachOther() {
        let graph = Graph()
        let first = Subgraph(graph: graph), second = Subgraph(graph: graph), other = Subgraph(graph: graph)
        first.addChild(second)
        second.addChild(first)
        #expect(first.isAncestor(of: second) && second.isAncestor(of: first))
        #expect(!other.isAncestor(of: first))
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }
        let rules = [first, second].map { subgraph in subgraph.apply { graph.makeRule(Doing { input.value }) } }
        rules.forEach { $0.setFlags(1, mask: 255) }
        first.update(flags: 1)
        #expect(!rules.contains(where: isDirty))
        first.invalidate()
        #expect(!first.isValid && !second.isValid && other.isValid)
        other.addChild(first)
        other.update()
        #expect(other.isValid)
    }
}
