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
}
