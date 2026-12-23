@testable import AtomicGraph
import Testing

@Suite("Swift adapter graph lifetime")
struct GraphLifetimeTests {
    private struct Doubled: Rule {
        let source: Attribute<Int>
        var value: Int { source.value * 2 }
    }

    @Test func releasingTheLastOwnerReleasesAGraphWhoseRulesReadAttributes() {
        weak var released: Graph?
        do {
            let graph = Graph()
            released = graph
            let subgraph = Subgraph(graph: graph)
            let doubled = subgraph.apply {
                Attribute(Doubled(source: Attribute(value: 3)))
            }
            #expect(doubled.value == 6)
        }
        #expect(released == nil)
    }

    private final class Witness {}

    private struct Witnessed: Rule {
        let witness: Witness
        var value: Int { 1 }
    }

    @Test func aRuleGoesWithItsSubgraphAndNotWithTheGraph() {
        let graph = Graph()
        weak var released: Witness?
        do {
            let witness = Witness()
            released = witness
            let subgraph = Subgraph(graph: graph)
            let attribute = subgraph.apply { Attribute(Witnessed(witness: witness)) }
            #expect(attribute.value == 1)
            subgraph.invalidate()
        }
        #expect(released == nil)
    }

    @Test func releasingTheLastOwnerReleasesASharedGraphAndItsParent() {
        weak var releasedParent: Graph?
        weak var releasedShared: Graph?
        do {
            let parent = Graph()
            let shared = Graph(shared: parent)
            releasedParent = parent
            releasedShared = shared
            let subgraph = Subgraph(graph: shared)
            let input = subgraph.apply { Attribute(value: 1) }
            #expect(input.value == 1)
        }
        #expect(releasedShared == nil)
        #expect(releasedParent == nil)
    }

    @Test func handlesFromAReleasedSharedViewResolveThroughTheirLiveParent() {
        let parent = Graph()
        var shared: Graph? = Graph(shared: parent)
        weak var releasedShared = shared
        let subgraph = Subgraph(graph: shared!)
        let input = subgraph.apply { Attribute(value: 4) }
        let weakInput = WeakAttribute(input)
        #expect(weakInput.value == 4)
        shared = nil
        // Releasing the view releases its context, which invalidates the subgraphs created in it.
        #expect(releasedShared == nil)
        #expect(subgraph.graph === parent)
        #expect(!subgraph.isValid)
        #expect(weakInput.value == nil)
        #expect(weakInput.attribute == nil)
    }

    @Test func aRuleMadeThroughASharedViewGoesOnWithoutIt() {
        let parent = Graph()
        var shared: Graph? = Graph(shared: parent)
        let subgraph = Subgraph(graph: parent)
        let input = subgraph.apply { Attribute(value: 1) }
        let doubled = subgraph.apply { shared!.makeRule { input.value * 2 } }
        #expect(doubled.value == 2)
        shared = nil
        input.setValue(4)
        #expect(doubled.value == 8)
    }

    @Test func aContextKeepsNoGraphAliveAndStillWorksWhileItsGraphLives() {
        weak var released: Graph?
        var context: GraphContext?
        do {
            let graph = Graph()
            released = graph
            context = graph.currentContext
            #expect(context?.graph === graph)
        }
        #expect(released == nil)
        context = nil
    }

    @Test func aWeakAttributeReturnsNilOnceItsGraphIsReleased() {
        var retained: [WeakAttribute<Int>] = []
        weak var released: Graph?
        do {
            let graph = Graph()
            released = graph
            let subgraph = Subgraph(graph: graph)
            let input = subgraph.apply { Attribute(value: 5) }
            let weakInput = WeakAttribute(input)
            #expect(weakInput.value == 5)
            #expect(weakInput.attribute == input)
            retained.append(weakInput)
        }
        #expect(released == nil)
        #expect(retained[0].value == nil)
        #expect(retained[0].attribute == nil)
    }

    @Test func handlesStayEquatableAndHashableAfterTheirGraphIsReleased() {
        var handles: Set<Attribute<Int>> = []
        var subgraphs: Set<Subgraph> = []
        do {
            let graph = Graph()
            let subgraph = Subgraph(graph: graph)
            let input = subgraph.apply { Attribute(value: 1) }
            handles.insert(input)
            subgraphs.insert(subgraph)
        }
        #expect(handles.count == 1)
        #expect(subgraphs.count == 1)
        #expect(handles.first == handles.first)
    }
}
