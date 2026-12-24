@testable import AtomicGraph
import Testing

@Suite("Swift adapter graphs that share their storage")
struct SharedGraphTests {
    private struct Copy: Rule {
        let source: Attribute<Int>
        var value: Int { source.value }
    }

    private struct Redirect: Rule {
        let view: IndirectAttribute<Int>
        let target: Attribute<Int>, input: Attribute<Int>
        let ran: () -> Void
        var value: Int {
            ran()
            view.source = target
            return input.value
        }
    }

    private struct Point: Equatable { var x: Int, y: Int }

    /// A graph, one that shares its storage, and a subgraph of each.
    private func pair() -> (Graph, Graph, Subgraph, Subgraph) {
        let first = Graph(), second = Graph(shared: first)
        return (first, second, Subgraph(graph: first), Subgraph(graph: second))
    }

    @Test func theFirstGraphIsToldOfTheChangesOfAnother() {
        let (first, second, mine, theirs) = pair()
        let input = theirs.apply { Attribute(value: 1) }
        let reader = mine.apply { Attribute(Copy(source: Attribute(Copy(source: input)))) }
        var told: [AnyAttribute] = []
        first.currentContext.setInvalidationCallback { told.append($0) }
        #expect(reader.value == 1)
        input.value = 2
        input.value = 3
        #expect(told == [input.identifier])
        #expect(input.value == 3)
        #expect(reader.value == 3)
        input.value = 4
        #expect(told.count == 2)
        withExtendedLifetime(second) {}
    }

    @Test func whatIsReadWhenToldIsNoInputOfTheRuleThatRuns() {
        let (first, second, mine, theirs) = pair()
        let (input, target, other, view) = mine.apply {
            let input = Attribute(value: 1)
            return (input, Attribute(value: 2), Attribute(value: 3), IndirectAttribute(source: input))
        }
        let reader = theirs.apply { Attribute(Copy(source: Attribute(Copy(source: view.projectedValue)))) }
        var runs = 0
        let redirects = mine.apply { Attribute(Redirect(view: view, target: target, input: input) { runs += 1 }) }
        #expect(reader.value == 1)
        var seen = 0, isInRule = true
        second.currentContext.setInvalidationCallback { _ in
            isInRule = ActiveEvalContext.current != nil
            seen = other.value
        }
        #expect(redirects.value == 1)
        #expect(seen == 3 && !isInRule)
        other.value = 4
        #expect(redirects.value == 1 && runs == 1)
        #expect(reader.value == 2)
        withExtendedLifetime(first) {}
    }

    @Test func theFirstGraphEndsWithoutTheOthers() {
        let (first, second, mine, theirs) = pair()
        let input = theirs.apply { Attribute(value: 1) }
        first.invalidate()
        #expect(!mine.isValid && theirs.isValid)
        input.value = 2
        #expect(input.value == 2)
        second.invalidate()
        #expect(!theirs.isValid)
    }

    @Test func aWriteMayEndTheGraphOfWhatIsWritten() {
        let (first, second, mine, theirs) = pair()
        let input = mine.apply { Attribute(value: 1) }
        let reader = theirs.apply { Attribute(Copy(source: Attribute(Copy(source: input)))) }
        #expect(reader.value == 1)
        second.currentContext.setInvalidationCallback { _ in first.invalidate() }
        input.value = 2
        #expect(!mine.isValid && theirs.isValid)
    }

    @Test func whatAnUpdateCallbackInvalidatesGoesLater() {
        let (first, second, mine, theirs) = pair()
        let input = mine.apply { Attribute(value: 1) }
        let rule = mine.apply { Attribute(Copy(source: input)) }
        var gone = false
        _ = theirs.addObserver { gone = true }
        second.currentContext.setUpdateCallback {
            theirs.invalidate()
            #expect(!theirs.isValid && !gone)
            #expect(ActiveEvalContext.current == nil && rule.value == 1)
        }
        second.currentContext.setNeedsUpdate()
        #expect(rule.value == 1)
        #expect(!theirs.isValid)
        Subgraph(graph: first).invalidate()
        #expect(gone)
    }

    @Test func anAttributeIsTheSameThroughAnyGraph() {
        let (first, second, mine, theirs) = pair()
        let input = mine.apply { Attribute(value: 1) }
        let view = theirs.apply { IndirectAttribute(source: input) }
        let ways = [input, view.source, theirs.apply { WeakAttribute(input).attribute! }, input.unsafeCast(to: Int.self)]
        #expect(ways.allSatisfy { $0 == input && $0.graph === first && $0.subgraph == mine })
        #expect(Set(ways).count == 1)
        #expect(view.projectedValue.graph === second && view.projectedValue.subgraph == theirs)
        #expect(theirs.apply { WeakAttribute(input) } == mine.apply { WeakAttribute(input) })
        #expect(first.rootSubgraph == second.rootSubgraph)
        let other = Graph(), another = Subgraph(graph: other).apply { Attribute(value: 1) }
        #expect(another != input && another.subgraph.graph === other)
        second.invalidate()
        #expect(ways[1] == input && ways[1].graph === first)
    }

    @Test func anAttributeKnowsItsSubgraphWhateverTheCurrentOneIs() {
        let (first, second, mine, theirs) = pair()
        let input = mine.apply { Attribute(value: Point(x: 1, y: 2)) }
        // What is made is of the subgraph that is current, and not of the graph that is asked for it.
        let part = theirs.apply { input.unsafeOffset(at: 8, as: Int.self) }
        let rule = theirs.apply { first.makeRule { part.value } }
        let view = theirs.apply { input.createIndirect() }
        for made in [part, rule] { #expect(made.graph === second && made.subgraph == theirs) }
        #expect(view.graph === second && view.subgraph == theirs)
        // All of a view is that view.
        #expect(mine.apply { view.unsafeOffset(at: 0, as: Point.self) } == view)
        #expect(mine.apply { view.unsafeOffset(at: 0, as: Point.self) }.graph === second)
        #expect(theirs.apply { input.subgraph } == mine && input.subgraph == mine)
        #expect(rule.value == 2)
    }

    @Test func theSourceOfAViewOfAPartIsTheWhole() {
        let (first, second, mine, theirs) = pair()
        let whole = mine.apply { Attribute(value: Point(x: 1, y: 2)) }
        let part = theirs.apply { whole.unsafeOffset(at: 8, as: Int.self) }
        let view = mine.apply { IndirectAttribute(source: part) }
        #expect(view.source.identifier == whole.identifier)
        #expect(view.source.graph === first && view.source.subgraph == mine)
        theirs.invalidate()
        whole.value = Point(x: 3, y: 4)
        #expect(view.projectedValue.value == 4)
        withExtendedLifetime(second) {}
    }

    @Test func aRuleThatGivesTheSameAttributeByAnotherWayGivesNothingNew() {
        let (first, second, mine, theirs) = pair()
        let input = mine.apply { Attribute(value: 1) }, turn = mine.apply { Attribute(value: 0) }
        let view = theirs.apply { IndirectAttribute(source: input) }
        var runs = 0
        let given = mine.apply { first.makeRule { turn.value % 2 == 0 ? input : view.source } }
        let reader = mine.apply { first.makeRule { () -> Int in runs += 1; return given.value.value } }
        for each in 0..<4 {
            turn.value = each
            #expect(reader.value == 1 && runs == 1)
        }
        withExtendedLifetime(second) {}
    }

    @Test func oneThatNobodyHasUsedStaysWhenTheFirstOneEnds() {
        let first = Graph(), second = Graph(shared: first), third = Graph(shared: second)
        let mine = Subgraph(graph: first)
        var gone = 0
        _ = mine.addObserver { gone += 1 }
        first.invalidate()
        #expect(gone == 1 && !mine.isValid)
        second.invalidate()
        let theirs = Subgraph(graph: third)
        let input = theirs.apply { Attribute(value: 1) }
        let rule = theirs.apply { Attribute(Copy(source: input)) }
        #expect(theirs.isValid && rule.value == 1)
        input.value = 2
        #expect(rule.value == 2)
        withExtendedLifetime((first, second, third)) {}
    }

    @Test func eachOneHasItsNumberFromTheStart() {
        let first = Graph(), second = Graph(shared: first), third = Graph(shared: first)
        // The last one is used before the other one.
        let theirs = Subgraph(graph: third), mine = Subgraph(graph: second)
        #expect(first.contextID < second.contextID && second.contextID < third.contextID)
        #expect(second.currentContext.id == second.contextID && second.currentContext.graph === second)
        #expect(theirs.apply { Attribute(value: 1) }.subgraph.apply { Attribute(value: 2) }.graph === third)
        #expect(mine.apply { Attribute(value: 1) }.graph === second)
        withExtendedLifetime(first) {}
    }
}
