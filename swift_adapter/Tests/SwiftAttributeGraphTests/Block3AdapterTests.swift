import SwiftAttributeGraph
import Testing

@Suite("SwiftAdapter Block 3 (Cancel, Profiling, Description/JSON)")
struct Block3AdapterTests {
    private struct CancelRule: ResumableRule {
        let src: Attribute<Int>
        var initialized = false

        mutating func resume(_ context: inout ResumableRuleContext<Int>) -> RuleStep {
            switch context.poll(src) {
            case .pending:
                return .needsInput(src.identifier)
            case .ready(let v):
                if v == 7 && initialized {
                    Graph.cancelUpdate()
                    #expect(Graph.updateWasCancelled)
                    return .finished
                }
                initialized = true
                context.value = v + 10
                return .finished
            }
        }
    }

    @Test func cooperativeCancellationPreservesPreviousValue() {
        let graph = Graph()
        let (src, rule) = graph.rootSubgraph.apply {
            let s = Attribute(value: 2)
            let r = graph.makeResumableRule(CancelRule(src: s))
            return (s, r)
        }

        #expect(rule.value == 12)
        src.value = 7
        #expect(rule.value == 12)
        src.value = 5
        #expect(rule.value == 15)
    }

    @Test func profilingAndDescriptions() {
        let graph = Graph()
        graph.startProfiling()
        let (a, b) = graph.rootSubgraph.apply {
            let a = Attribute(value: 1)
            let b = graph.makeRule { a.value + 2 }
            return (a, b)
        }
        #expect(b.value == 3)
        _ = a
        graph.stopProfiling()
        #expect(!graph.description.isEmpty)
        #expect(graph.dotDescription.contains("digraph"))
        #expect(graph.jsonDescription.contains("{"))
        graph.resetProfile()
    }
}
