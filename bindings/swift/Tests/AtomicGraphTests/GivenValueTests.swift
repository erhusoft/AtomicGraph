@testable import AtomicGraph
import Testing

@Suite("Swift adapter values that a rule gives before it ends")
struct GivenValueTests {
    private final class Log { var lines: [String] = [] }

    private struct Told: Equatable {
        let n: Int, text: String
        let log: Log
        static func == (a: Told, b: Told) -> Bool {
            a.log.lines.append("\(a.n)=\(b.n)")
            return a.n == b.n
        }
    }

    private struct Steps<Value>: StatefulRule {
        let run: (Steps<Value>) -> Void
        func updateValue() { run(self) }
    }

    @Test func whoReadsItRunsWhenItGoesBack() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let input = Attribute(value: 1)
            let given = Attribute(Steps<Int> { $0.value = 7; $0.value = input.value; $0.value = 7 })
            var runs = 0
            let reader = graph.makeRule { () -> Int in runs += 1; return given.value }
            #expect(reader.value == 7 && runs == 1)
            input.value = 2
            #expect(reader.value == 7 && runs == 2)
            input.value = 7
            #expect(reader.value == 7 && runs == 2)
        }
    }

    @Test func oneThatIsEqualLeavesTheOneThereIs() {
        let graph = Graph(), log = Log()
        Subgraph(graph: graph).apply {
            // The first values of a type that a graph compares go by their bytes.
            _ = Attribute(Steps<Told> { rule in ["", "-"].forEach { rule.value = Told(n: 1, text: $0, log: log) } }).value
            log.lines = []
            let input = Attribute(value: "a")
            let given = Attribute(Steps<Told> {
                let text = input.value
                $0.value = Told(n: 1, text: text, log: log)
                $0.value = Told(n: 1, text: text + "!", log: log)
                log.lines.append($0.value.text)
            })
            #expect(given.value.text == "a")
            #expect(log.lines == ["1=1", "a"])
            input.value = "b"
            #expect(given.value.text == "a")
        }
    }

    @Test func oneThatGivesNothingIsNotCompared() {
        let graph = Graph(), log = Log()
        Subgraph(graph: graph).apply {
            let input = Attribute(value: 1)
            let given = Attribute(Steps<Told> { if input.value == 1 { $0.value = Told(n: 1, text: "", log: log) } })
            #expect(given.value.n == 1)
            input.value = 2
            #expect(given.value.n == 1)
            #expect(log.lines.isEmpty)
        }
    }

    @Test func itAddsToItsOwnValue() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let input = Attribute(value: 1)
            let total = Attribute(Steps<Int> { rule in
                let step = input.value
                if !rule.hasValue { rule.value = 0 }
                #expect(rule.hasValue)
                for _ in 0..<3 { rule.value += step }
            })
            #expect(total.value == 3)
            input.value = 2
            #expect(total.value == 9)
        }
    }
}
