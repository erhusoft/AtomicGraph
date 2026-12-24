import AtomicGraph
import Testing

@Suite("SwiftAdapter Block 2 (Indirect, Weak, Offset, Context, Subgraph)")
struct Block2AdapterTests {
    private struct Pair: Equatable {
        var x: Int
        var y: Int
    }

    private final class Counter { var count = 0 }

    @Test func indirectRedirectionAndReset() {
        let graph = Graph()
        let (a, b, ind, consumer) = graph.rootSubgraph.apply {
            let a = Attribute(value: 10)
            let b = Attribute(value: 20)
            let ind = IndirectAttribute(source: a)
            let c = graph.makeRule { ind.projectedValue.value * 2 }
            return (a, b, ind, c)
        }

        #expect(consumer.value == 20)
        ind.source = b
        #expect(consumer.value == 40)
        b.value = 25
        #expect(consumer.value == 50)
        ind.resetSource()
        #expect(consumer.value == 20)
        _ = a
    }

    @Test func weakAttributeBecomesNilWhenTerminalSourceDies() {
        let graph = Graph()
        let sg = Subgraph(graph: graph)
        let src = sg.apply { Attribute(value: 99) }
        let ind = graph.rootSubgraph.apply { IndirectAttribute(source: src) }
        let weak = WeakAttribute(ind.projectedValue)

        #expect(weak.wrappedValue == 99)
        #expect(weak.attribute != nil)

        sg.invalidate()
        #expect(weak.wrappedValue == nil)
        // A rule reads the same, and does not depend on it.
        let (other, reader) = graph.rootSubgraph.apply { (Attribute(value: 5), graph.makeRule { weak.wrappedValue ?? -1 }) }
        #expect(reader.value == -1)
        ind.source = other
        #expect(reader.value == -1)
        #expect(weak.wrappedValue == 5)
    }

    @Test func indirectOutlivesThePartThatItWasGiven() {
        let graph = Graph()
        let sg = Subgraph(graph: graph)
        let (first, pair, consumer, ind) = graph.rootSubgraph.apply {
            let first = Attribute(value: 1), pair = Attribute(value: Pair(x: 1, y: 2)), ind = IndirectAttribute(source: first)
            return (first, pair, graph.makeRule { ind.projectedValue.value * 10 }, ind)
        }
        ind.source = sg.apply { pair.unsafeOffset(at: MemoryLayout<Pair>.offset(of: \.y)!, as: Int.self) }
        #expect(consumer.value == 20)
        sg.invalidate()
        pair.value.y = 3
        #expect(consumer.value == 30)
        ind.resetSource()
        #expect(consumer.value == 10)
        _ = first
    }

    @Test func offsetFieldProjectionAndPartialCut() {
        let graph = Graph()
        let evals = Counter()
        let yOffset = MemoryLayout<Pair>.offset(of: \.y)!
        let (pair, consumer) = graph.rootSubgraph.apply {
            let p = Attribute(value: Pair(x: 1, y: 2))
            let y = p.unsafeOffset(at: yOffset, as: Int.self)
            let c = graph.makeRule {
                evals.count += 1
                return y.value * 10
            }
            return (p, c)
        }

        #expect(consumer.value == 20)
        #expect(evals.count == 1)

        // Mutating x only must not re-evaluate consumer.
        pair.value = Pair(x: 999, y: 2)
        #expect(consumer.value == 20)
        #expect(evals.count == 1)

        // Mutating y re-evaluates consumer.
        pair.value = Pair(x: 999, y: 5)
        #expect(consumer.value == 50)
        #expect(evals.count == 2)
    }

    @Test func subgraphFlagsUpdateAndObserver() {
        let graph = Graph()
        let sg = Subgraph(graph: graph)
        var observed = 0
        let obsId = sg.addObserver { observed += 1 }
        let (input, rule) = sg.apply {
            let i = Attribute(value: 3)
            let r = graph.makeRule { i.value + 4 }
            r.setFlags(0x1)
            return (i, r)
        }

        #expect(rule.flags == 0x1)
        #expect(sg.isDirty(flags: 0x1))
        sg.update(flags: 0x1)
        #expect(!sg.isDirty(flags: 0x1))
        #expect(rule.value == 7)

        input.value = 10
        #expect(sg.isDirty(flags: 0x1))

        sg.invalidate()
        #expect(observed == 1)
        _ = obsId
    }
}
