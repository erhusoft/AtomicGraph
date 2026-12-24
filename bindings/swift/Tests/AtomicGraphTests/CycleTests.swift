import Testing
@testable import AtomicGraph

/// Rules that need themselves. Each warns once in the error output.
struct CycleTests {
    private final class Box { var runs: [Int] = [], other: Attribute<Int>! }

    private struct Plain: Rule {
        let on: Attribute<Bool>, box: Box
        var value: Int { on.value ? box.other.value + 1 : 100 }
    }
    private struct Starting: Rule {
        let box: Box
        static var initialValue: Int? { 7 }
        var value: Int { box.runs.append(1); return box.other.value + 1 }
    }
    private struct Remembering: StatefulRule {
        typealias Value = Int
        let box: Box
        var runs = 0
        mutating func updateValue() {
            runs += 1
            box.runs.append(runs)
            value = runs == 1 ? box.other.value : 5
        }
    }
    private struct Next: Rule {
        let of: Attribute<Int>
        var value: Int { of.value + 1 }
    }

    @Test func aCycleGoesOnWithTheValueThereIs() {
        let graph = Graph(), box = Box()
        Subgraph(graph: graph).apply {
            let on = Attribute(value: false), rule = Attribute(Plain(on: on, box: box))
            box.other = Attribute(Next(of: rule))
            #expect(box.other.value == 101)
            on.value = true
            #expect(box.other.value == 103)
            #expect(rule.value == 102)
            on.value = false
            #expect(box.other.value == 101)
        }
    }

    @Test func aRuleSaysWhatToUseBeforeItHasAValue() {
        let graph = Graph(), box = Box()
        Subgraph(graph: graph).apply {
            let rule = Attribute(Starting(box: box))
            box.other = Attribute(Next(of: rule))
            #expect(rule.value == 9)
            #expect(box.runs == [1])
        }
    }

    @Test func aStatefulRuleRunsAgainInsideItsOwnRun() {
        let graph = Graph(), box = Box()
        Subgraph(graph: graph).apply {
            let rule = Attribute(Remembering(box: box))
            box.other = Attribute(Next(of: rule))
            #expect(rule.value == 6)
            #expect(box.runs == [1, 2])
            rule.invalidateValue()
            #expect(rule.value == 5)
            #expect(box.runs == [1, 2, 3])
        }
    }
}
