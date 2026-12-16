import AtomicGraph
import Testing

@Suite("SwiftAdapter Block 1 (C11 ABI)")
struct Block1AdapterTests {
    private struct CustomEq: Equatable {
        var value: Int
        var tag: String
        static func == (lhs: CustomEq, rhs: CustomEq) -> Bool { lhs.value == rhs.value }
    }

    private final class Counter { var count = 0 }

    private struct PlusOneResumable: ResumableRule {
        let source: Attribute<Int>
        mutating func resume(_ context: inout ResumableRuleContext<Int>) -> RuleStep {
            switch context.poll(source) {
            case .pending: return .needsInput(source.identifier)
            case .ready(let v):
                context.value = v + 1
                return .finished
            }
        }
    }

    @Test func inputRuleAndSubgraphInvalidation() {
        let graph = Graph()
        let sg = Subgraph(graph: graph)
        let evals = Counter()
        let (input, doubled) = sg.apply {
            let i = Attribute(value: 7)
            let d = graph.makeRule {
                evals.count += 1
                return i.value * 2
            }
            return (i, d)
        }

        #expect(doubled.value == 14)
        #expect(evals.count == 1)

        // Equal write cuts propagation.
        input.value = 7
        #expect(doubled.value == 14)
        #expect(evals.count == 1)

        input.value = 10
        #expect(doubled.value == 20)
        #expect(evals.count == 2)

        #expect(sg.isValid)
        sg.invalidate()
        #expect(!sg.isValid)
    }

    @Test func positiveAndNegativeZeroUseByteComparisonInEquatableUnlessPOD() {
        let graph = Graph()
        let evals = Counter()
        let (d, consumer) = graph.rootSubgraph.apply {
            let d = Attribute(value: 0.0, policy: .comparison(.equatableUnlessPOD))
            let c = graph.makeRule {
                evals.count += 1
                return d.value == 0.0 ? 1 : 2
            }
            return (d, c)
        }

        #expect(consumer.value == 1)
        #expect(evals.count == 1)

        // +0.0 -> -0.0 differs in sign bit -> equatableUnlessPOD on POD Double must propagate!
        d.value = -0.0
        #expect(consumer.value == 1)
        #expect(evals.count == 2)
    }

    @Test func customEquatableNonPODIgnoresNonEqualField() {
        let graph = Graph()
        let evals = Counter()
        let (src, consumer) = graph.rootSubgraph.apply {
            let s = Attribute(value: CustomEq(value: 5, tag: "a"), policy: .viewValue)
            let c = graph.makeRule {
                evals.count += 1
                return s.value.value * 10
            }
            return (s, c)
        }

        #expect(consumer.value == 50)
        #expect(evals.count == 1)

        // The first comparison of a type is bytewise, so this equal write still propagates.
        src.value = CustomEq(value: 5, tag: "b")
        #expect(consumer.value == 50)
        #expect(evals.count == 2)

        // Same `value`, different `tag` -> CustomEq.== returns true -> cut!
        src.value = CustomEq(value: 5, tag: "c")
        #expect(consumer.value == 50)
        #expect(evals.count == 2)

        src.value = CustomEq(value: 6, tag: "c")
        #expect(consumer.value == 60)
        #expect(evals.count == 3)
    }

    @Test func resumableRuleDeepColdChain() {
        let graph = Graph()
        let depth = 10_000
        let (head, tail) = graph.rootSubgraph.apply {
            let head = Attribute(value: 0)
            var cur = head
            for _ in 0..<depth {
                cur = graph.makeResumableRule(PlusOneResumable(source: cur))
            }
            return (head, cur)
        }

        #expect(tail.value == depth)
        head.value = 42
        #expect(tail.value == 42 + depth)
    }
}
