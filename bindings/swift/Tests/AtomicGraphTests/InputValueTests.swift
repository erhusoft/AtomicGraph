import Testing
@testable import AtomicGraph

/// Reads on behalf of an attribute that is not the one that runs.
struct InputValueTests {
    private final class Box { var me: AnyAttribute!, runs = 0 }
    /// Something that is worked out when it is asked for, and kept.
    private final class Measurer {
        private var kept: Int?
        private let measure: () -> Int
        init(_ measure: @escaping () -> Int) { self.measure = measure }
        var size: Int {
            if kept == nil { kept = measure() }
            return kept!
        }
    }
    private struct Container: Rule {
        let child: Attribute<Int>, box: Box
        var value: Measurer {
            let graph = child.graph, child = child, me = box.me!
            box.runs += 1
            return Measurer { graph.inputValue(of: child, for: me) }
        }
    }
    private struct Place: Rule {
        let container: Attribute<Measurer>
        var value: Int { container.value.size }
    }
    private struct Copy: Rule {
        let of: Attribute<Int>
        var value: Int { of.value }
    }
    private struct Asker: StatefulRule {
        typealias Value = Measurer
        let child: Attribute<Int>
        func updateValue() {
            let context = context, child = child
            value = Measurer { context[child] }
        }
    }

    @Test func aMeasurerFollowsWhatItMeasures() {
        let graph = Graph(), box = Box()
        Subgraph(graph: graph).apply {
            let child = Attribute(value: 10), container = Attribute(Container(child: child, box: box))
            box.me = container.identifier
            let place = Attribute(Place(container: container))
            #expect(place.value == 10)
            for size in [20, 30, 40] {
                child.value = size
                #expect(place.value == size)
            }
            #expect(box.runs == 4)
        }
    }

    @Test func aContextReadsForItsAttributeWhenItsRuleHasEnded() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let child = Attribute(value: 1), place = Attribute(Place(container: Attribute(Asker(child: child))))
            #expect(place.value == 1)
            child.value = 2
            #expect(place.value == 2)
        }
    }

    @Test func itSaysWhetherItChangedForTheReader() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let a = Attribute(value: 1), b = Attribute(value: 1), reader = Attribute(Copy(of: a))
            let context = AnyRuleContext(attribute: reader)
            #expect(reader.value == 1)
            #expect(context.changedValue(of: b) == (1, false))
            b.value = 2
            #expect(context.changedValue(of: b) == (2, true))
            #expect(reader.value == 1)
            #expect(context.changedValue(of: b) == (2, false))
        }
    }
}
