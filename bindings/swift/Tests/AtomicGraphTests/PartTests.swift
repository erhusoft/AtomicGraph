@testable import AtomicGraph
import Testing

@Suite("Swift adapter parts of values with references")
struct PartTests {
    private final class Object {}
    /// Only `n` counts.
    private struct Loose: Equatable {
        var n: Int, hidden = 0
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.n == rhs.n }
    }
    private struct Whole {
        var n = 1, text = "a", object: Object, loose = Loose(n: 1), maybe: String? = nil
        var count: Int { text.count }
    }
    private struct Reader<Value>: Rule {
        let part: Attribute<Value>
        let ran: () -> Void
        var value: Value { ran(); return part.value }
    }

    /// Text in a place of its own.
    private func text(_ last: Character) -> String { String(repeating: "x", count: 40) + String(last) }

    private func part<Value>(_ whole: Attribute<Whole>, _ path: KeyPath<Whole, Value>) -> Attribute<Value> {
        whole.unsafeOffset(at: MemoryLayout<Whole>.offset(of: path)!)
    }

    @Test func aPartIsReadWhereItIs() {
        let graph = Graph()
        graph.rootSubgraph.apply {
            let whole = Attribute(value: Whole(object: Object(), maybe: "b"))
            let name = part(whole, \.text), maybe = whole[keyPath: \.maybe], count = whole[keyPath: \.count]
            #expect(name.value == "a" && maybe.value == "b" && count.value == 1)
            whole.value.text = text("c")
            whole.value.maybe = nil
            #expect(name.value == text("c") && maybe.value == nil && count.value == 41)
        }
    }

    @Test func anObjectGoesWithTheValueThatHasIt() {
        let graph = Graph()
        graph.rootSubgraph.apply {
            weak var first: Object?
            let whole: Attribute<Whole>
            do {
                let object = Object()
                first = object
                whole = Attribute(value: Whole(object: object))
            }
            let object = part(whole, \.object), view = IndirectAttribute(source: object)
            let reader = Attribute(Reader(part: view.projectedValue) {})
            #expect(object.value === first && view.projectedValue.value === first)
            // Nobody but a rule that gives it keeps it.
            _ = part(whole, \.object).value
            whole.value.object = Object()
            #expect(first == nil)
            #expect(reader.value === object.value)
        }
    }

    @Test func aPartChangesWhenTheWholeWouldSaySo() {
        let graph = Graph()
        graph.rootSubgraph.apply {
            var ran: [String] = []
            func reader<Value>(_ name: String, _ path: KeyPath<Whole, Value>) -> () -> Void {
                let reader = Attribute(Reader(part: part(whole, path)) { ran.append(name) })
                return { _ = reader.value }
            }
            let whole = Attribute(value: Whole(text: text("a"), object: Object()))
            let readers = [reader("n", \.n), reader("text", \.text), reader("loose", \.loose), reader("hidden", \.loose.hidden)]
            func change(_ body: (inout Whole) -> Void) -> [String] {
                ran = []
                var value = whole.value
                body(&value)
                whole.value = value
                readers.forEach { $0() }
                return ran
            }
            // The first time that values of the type are compared, their bytes count.
            _ = change { $0.object = Object() }
            #expect(change { $0.n = 2 } == ["n"])
            #expect(change { $0.n = 3; $0.text = text("a") } == ["n"])
            #expect(change { $0.text = text("b") } == ["text"])
            // As a whole it is equal, and a part of it has only its bytes.
            #expect(change { $0.n = 4; $0.loose.hidden = 5 } == ["n", "hidden"])
            #expect(change { $0.loose.n = 2 } == ["loose"])
        }
    }

    @Test func aPartMayBeComparedByItself() {
        let graph = Graph()
        graph.rootSubgraph.apply {
            var runs = 0
            let whole = Attribute(value: Whole(object: Object()))
            let offset = MemoryLayout<Whole>.offset(of: \.loose)!
            let bytes = whole.unsafeOffset(at: offset, as: Loose.self, policy: .comparison(.bitwise))
            let reader = Attribute(Reader(part: bytes) { runs += 1 })
            _ = reader.value
            whole.value.object = Object()
            _ = reader.value
            #expect(runs == 1)
            // Alone it would leave a value equal to the one before.
            var value = whole.value
            value.loose.hidden = 1
            value.n = 2
            whole.value = value
            #expect(reader.value.hidden == 1 && runs == 2)
        }
    }
}
