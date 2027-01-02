import Testing
@testable import AtomicGraph

/// Reads that the rule does not bring up to date before it runs.
struct UnprefetchedTests {
    private final class Log { var steps: [String] = [] }
    private struct Later: Rule {
        let source: Attribute<Int>, log: Log
        var value: Int {
            log.steps.append("later")
            return source.value * 10
        }
    }
    private struct Reader: Rule {
        let first: Attribute<Int>, later: Attribute<Int>, log: Log, unprefetched: Bool
        var value: Int {
            log.steps.append("begin")
            let value = unprefetched ? later.unprefetchedValue : later.value
            log.steps.append("end")
            return first.value + value
        }
    }

    @Test(arguments: [false, true])
    func whatIsNotPrefetchedIsBroughtUpToDateWhenItIsRead(unprefetched: Bool) {
        let graph = Graph(), log = Log()
        Subgraph(graph: graph).apply {
            let source = Attribute(value: 1), first = Attribute(value: 0)
            let later = Attribute(Later(source: source, log: log))
            let reader = Attribute(Reader(first: first, later: later, log: log, unprefetched: unprefetched))
            #expect(reader.value == 10)
            log.steps = []
            source.value = 2
            #expect(reader.value == 20)
            #expect(log.steps == (unprefetched ? ["begin", "later", "end"] : ["later", "begin", "end"]))
        }
    }

    @Test func aReaderRunsAgainWhenWhatItDoesNotPrefetchWasInvalidated() {
        let graph = Graph(), log = Log()
        Subgraph(graph: graph).apply {
            let source = Attribute(value: 1), first = Attribute(value: 0)
            let later = Attribute(Later(source: source, log: log))
            let reader = Attribute(Reader(first: first, later: later, log: log, unprefetched: true))
            #expect(reader.value == 10)
            log.steps = []
            first.value = 5
            #expect(reader.value == 15)
            #expect(log.steps == ["begin", "end"])
        }
    }
}
