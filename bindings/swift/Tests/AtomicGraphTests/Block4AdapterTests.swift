import AtomicGraph
import Testing

@Suite("SwiftAdapter Block 4 (comparison, rule bodies and change state)")
struct Block4AdapterTests {
    private struct Tagged: Equatable {
        var value: Int
        var tag: Int
        static func == (lhs: Tagged, rhs: Tagged) -> Bool { lhs.value == rhs.value }
    }

    /// Used only by `compareValuesIsBytewiseUntilItsFirstRequest`: the warm state is kept per type.
    private struct Standalone: Equatable {
        var value: Int
        var tag: Int
        static func == (lhs: Standalone, rhs: Standalone) -> Bool { lhs.value == rhs.value }
    }

    private final class Box { var flags: [Bool] = [] }

    private struct SeedRule: StatefulRule {
        typealias Value = Int
        let source: Attribute<Int>
        var seed = 0
        mutating func updateValue() {
            if seed == 0 { seed = source.value }
            value = seed
        }
    }

    private struct ChangeProbeRule: StatefulRule {
        typealias Value = Int
        let a: Attribute<Int>
        let b: Attribute<Int>
        let box: Box
        mutating func updateValue() {
            let first = context.changedValue(of: a)
            let second = context.changedValue(of: b)
            box.flags = [first.changed, second.changed,
                         context.anyInputsChanged(excluding: [a.identifier]),
                         context.anyInputsChanged(excluding: [b.identifier])]
            value = first.value + second.value
        }
    }

    @Test func mutateBodyReachesTheStatefulRule() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let output = subgraph.apply { Attribute(SeedRule(source: Attribute(value: 41))) }
        #expect(output.value == 41)
        var seed = 0
        output.mutateBody(as: SeedRule.self, invalidating: false) { seed = $0.seed; $0.seed = 7 }
        #expect(seed == 41)
        output.mutateBody(as: SeedRule.self, invalidating: true) { seed = $0.seed }
        #expect(seed == 7)
    }

    @Test func ruleContextReportsWhichInputsChanged() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let box = Box()
        let (a, b, sum) = subgraph.apply {
            let a = Attribute(value: 1)
            let b = Attribute(value: 2)
            return (a, b, Attribute(ChangeProbeRule(a: a, b: b, box: box)))
        }
        #expect(sum.value == 3)
        #expect(box.flags[0] && box.flags[1])
        b.value = 3
        #expect(sum.value == 4)
        #expect(box.flags == [false, true, true, false])
        a.value = 4
        #expect(sum.value == 7)
        #expect(box.flags == [true, false, false, true])
    }

    @Test func setValueReportsWhetherTheValueChanged() {
        let graph = Graph()
        let input = Subgraph(graph: graph).apply { Attribute(value: 1) }
        #expect(!input.setValue(1))
        #expect(input.setValue(2))
    }

    @Test func firstComparisonOfAnAttributeTypeIsBytewise() {
        let graph = Graph()
        let input = Subgraph(graph: graph).apply { Attribute(value: Tagged(value: 1, tag: 1)) }
        #expect(input.setValue(Tagged(value: 1, tag: 2)))
        #expect(!input.setValue(Tagged(value: 1, tag: 3)))
    }

    @Test func compareValuesIsBytewiseUntilItsFirstRequest() {
        let options = ComparisonOptions(mode: .equatableAlways).union(.copyOnWrite)
        #expect(!compareValues(Standalone(value: 1, tag: 1), Standalone(value: 1, tag: 2), options: options))
        #expect(compareValues(Standalone(value: 1, tag: 1), Standalone(value: 1, tag: 2), options: options))
        #expect(!compareValues(Standalone(value: 1, tag: 1), Standalone(value: 1, tag: 2),
                               options: ComparisonOptions(mode: .bitwise)))
    }

    @Test func isAncestorFollowsChildEdges() {
        let graph = Graph()
        let parent = Subgraph(graph: graph)
        let child = Subgraph(graph: graph)
        #expect(!parent.isAncestor(of: child))
        parent.addChild(child)
        #expect(parent.isAncestor(of: child))
        #expect(!child.isAncestor(of: parent))
        parent.removeChild(child)
        #expect(!parent.isAncestor(of: child))
    }
}
