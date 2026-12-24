@testable import AtomicGraph
import Testing

@Suite("Subgraphs and graphs that nobody holds")
struct LetGoTests {
    private final class Log { var all: [String] = []; func told() -> [String] { defer { all = [] }; return all } }
    private final class Hold { var subgraph: Subgraph?; init(_ subgraph: Subgraph?) { self.subgraph = subgraph } }
    private struct Row { let number: Int, subgraph: Subgraph }

    private func held(_ graph: Graph, _ name: String, _ log: Log, in parent: Subgraph? = nil) -> Hold {
        let subgraph = Subgraph(graph: graph)
        _ = subgraph.addObserver { log.all.append(name) }
        parent?.addChild(subgraph)
        return Hold(subgraph)
    }

    @Test func aSubgraphEndsWithItsLastHandleWhateverItsParents() {
        let graph = Graph(), log = Log(), parent = held(graph, "parent", log), child = held(graph, "child", log, in: parent.subgraph)
        let input = child.subgraph!.apply { Attribute(value: 1) }, weak = WeakAttribute(input)
        var another: Subgraph? = input.subgraph
        child.subgraph = nil
        #expect(weak.value == 1 && another!.isValid && log.all.isEmpty)
        another = nil
        #expect(weak.attribute == nil && log.told() == ["child"] && parent.subgraph!.isValid)
    }

    @Test func aSubgraphLetGoInARuleEndsWithTheUpdate() {
        let graph = Graph(), log = Log(), parent = held(graph, "parent", log)
        let (key, rows) = parent.subgraph!.apply {
            let key = Attribute(value: 1)
            return (key, graph.makeRule { Row(number: key.value, subgraph: self.held(graph, "\(key.value)", log, in: parent.subgraph).subgraph!) })
        }
        graph.rootSubgraph.apply { rows.setFlags(1, mask: 1) }
        for number in 1...3 {
            key.value = number
            parent.subgraph!.update()
            #expect(rows.value.number == number && rows.value.subgraph.isValid && log.told() == (number > 1 ? ["\(number - 1)"] : []))
        }
    }

    @Test func aGraphThatNobodyHoldsTellsAndStillAnswers() {
        let log = Log()
        weak var released: Graph?
        var graph: Graph? = Graph()
        released = graph
        let subgraph = Subgraph(graph: graph!), other = Subgraph(graph: graph!)
        let input = subgraph.apply { Attribute(value: 1) }, double = other.apply { graph!.makeRule { input.value * 2 } }, weak = WeakAttribute(input)
        _ = subgraph.addObserver { log.all.append("\(input.value) \(other.isValid ? "\(double.value)" : "gone") \(subgraph.graph.rootSubgraph.isValid)") }
        graph = nil
        #expect(released == nil && log.told() == ["1 2 true"])
        #expect(!subgraph.isValid && !other.isAncestor(of: subgraph) && weak.attribute == nil)
        subgraph.invalidate()
    }

    @Test func theFirstGraphGoesBeforeAnotherOfItsStorage() {
        let log = Log()
        var first: Graph? = Graph()
        weak var released = first
        let second = Graph(shared: first!), mine = held(first!, "mine", log), theirs = held(second, "theirs", log)
        first = nil
        #expect(released == nil && log.told() == ["mine"] && !mine.subgraph!.isValid && theirs.subgraph!.isValid)
        #expect(theirs.subgraph!.apply { Attribute(value: 3) }.value == 3 && mine.subgraph!.graph === second)
    }

    @Test func theRootNeedsNobody() {
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: 1) }
        #expect(input.subgraph == graph.rootSubgraph && input.value == 1 && graph.rootSubgraph.isValid)
    }

    private struct Has: Rule { var subgraph: Subgraph?; var value: Int { 1 } }

    @Test func whatIsWrittenMayBeWhatHeldItsSubgraph() {
        let graph = Graph(), log = Log(), value = held(graph, "value", log), body = held(graph, "body", log)
        let row = value.subgraph!.apply { Attribute(value: Row(number: 1, subgraph: value.subgraph!)) }
        let rule = body.subgraph!.apply { Attribute(Has(subgraph: body.subgraph!)) }
        let reader = graph.rootSubgraph.apply { graph.makeRule { row.value.number + rule.value } }, weak = (WeakAttribute(row), WeakAttribute(rule))
        #expect(reader.value == 2)
        value.subgraph = nil
        body.subgraph = nil
        #expect(log.all.isEmpty)
        row.value = Row(number: 2, subgraph: graph.rootSubgraph)
        #expect(log.told() == ["value"] && weak.0.attribute == nil)
        rule.mutateBody(as: Has.self, invalidating: false) { $0.subgraph = nil }
        #expect(log.told() == ["body"] && weak.1.attribute == nil)
    }
}
