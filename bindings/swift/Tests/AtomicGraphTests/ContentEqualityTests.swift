@testable import AtomicGraph
import Testing

/// Values without an `==` of their own are compared by what they hold, so that a rule that gives the same again does not
/// make the ones that read it run.
@Suite("Content equality")
struct ContentEqualityTests {
    private func areEqual<T>(_ lhs: T, _ rhs: T) -> Bool {
        withUnsafePointer(to: lhs) { lhs in
            withUnsafePointer(to: rhs) { rhs in ContentEquality.areEqual(T.self, lhs, rhs) }
        }
    }

    private struct Label { var title: String; var size: Double; var tags: [String] }
    private struct Row<Content> { var label: Label; var content: Content; var action: () -> Void }
    private enum Choice { case none, text(Label), pair(Int, String), other(Label) }
    private protocol Shape {}
    private struct Circle: Shape { var name: String }
    private struct Square: Shape { var name: String }
    private class Model { var count = 0 }
    private final class Box: ComparedByContent {
        let label: Label
        init(_ label: Label) { self.label = label }
        var comparedContent: Any? { label }
    }
    private struct Weakly { weak var model: Model?; var name: String }

    /// Long enough not to be stored in place, and made anew each time.
    private func text(_ number: Int) -> String { String(repeating: "text ", count: 8) + "\(number)" }
    private func label(_ number: Int, tag: Int = 0) -> Label { Label(title: text(number), size: 12, tags: [text(tag)]) }

    @Test func structuresAreComparedByTheirProperties() {
        #expect(areEqual(label(1), label(1)))
        #expect(!areEqual(label(1), label(2)))
        #expect(!areEqual(label(1), label(1, tag: 1)))
        #expect(areEqual((label(1), 3), (label(1), 3)))
        #expect(!areEqual((label(1), 3), (label(1), 4)))
    }

    @Test func optionalsArraysAndEnumsAreComparedByTheirValues() {
        #expect(areEqual(Optional(label(1)), label(1)))
        #expect(!areEqual(Optional(label(1)), label(2)))
        #expect(!areEqual(Optional(label(1)), nil))
        #expect(areEqual([label(1), label(2)], [label(1), label(2)]))
        #expect(!areEqual([label(1), label(2)], [label(1), label(3)]))
        #expect(!areEqual([label(1)], [label(1), label(1)]))
        #expect(areEqual([Label](), []))
        #expect(areEqual(Choice.text(label(1)), .text(label(1))))
        #expect(!areEqual(Choice.text(label(1)), .other(label(1))))
        #expect(!areEqual(Choice.text(label(1)), .none))
        #expect(areEqual(Choice.none, .none))
        #expect(areEqual(Choice.pair(1, text(1)), .pair(1, text(1))))
        #expect(!areEqual(Choice.pair(1, text(1)), .pair(2, text(1))))
    }

    private enum One<Content> { case value(Content), nothing, neither }
    private enum Objects<Content> { case model(Model), other(Model), content(Content), action(() -> Void), empty }
    private indirect enum Nested { case leaf(Label), node(Nested, Int) }

    @Test func enumsAreComparedByTheirCaseAndValue() {
        #expect(areEqual(One.value(label(1)), .value(label(1))))
        #expect(!areEqual(One.value(label(1)), .value(label(2))))
        #expect(!areEqual(One.value(label(1)), .nothing))
        #expect(areEqual(One<Label>.nothing, .nothing))
        #expect(!areEqual(One<Label>.nothing, .neither))

        // The tag of this one is inside of the addresses of its objects.
        let model = Model()
        typealias Kind = Objects<[One<Label>]>
        #expect(areEqual(Kind.model(model), .model(model)))
        #expect(!areEqual(Kind.model(model), .other(model)))
        #expect(!areEqual(Kind.model(model), .model(Model())))
        #expect(areEqual(Kind.content([.value(label(1)), .nothing]), .content([.value(label(1)), .nothing])))
        #expect(!areEqual(Kind.content([.value(label(1)), .nothing]), .content([.value(label(2)), .nothing])))
        #expect(!areEqual(Kind.content([]), .empty))
        func action(_ title: String) -> () -> Void { { _ = title.count } }
        #expect(areEqual(Kind.action(action(text(1))), .action(action(text(1)))))
        #expect(!areEqual(Kind.action(action(text(1))), .action(action(text(2)))))

        #expect(areEqual(Nested.node(.leaf(label(1)), 1), .node(.leaf(label(1)), 1)))
        #expect(!areEqual(Nested.node(.leaf(label(1)), 1), .node(.leaf(label(2)), 1)))

        // Looking into them neither keeps the objects nor lets go of them.
        weak var kept: Model?
        do {
            let object = Model()
            kept = object
            for _ in 0..<100 { _ = areEqual(Kind.model(object), .model(Model())) }
            #expect(kept != nil)
        }
        #expect(kept == nil)
    }

    @Test func existentialsAreComparedByTheirTypeAndValue() {
        #expect(areEqual(Circle(name: text(1)) as any Shape, Circle(name: text(1))))
        #expect(!areEqual(Circle(name: text(1)) as any Shape, Circle(name: text(2))))
        #expect(!areEqual(Circle(name: text(1)) as any Shape, Square(name: text(1))))
        #expect(areEqual(label(1) as Any, label(1)))
        #expect(areEqual([Circle(name: text(1)) as any Shape], [Circle(name: text(1))]))
        #expect(!areEqual([Circle(name: text(1)) as any Shape], [Square(name: text(1))]))
        #expect(areEqual(Optional<any Shape>.some(Circle(name: text(1))), Circle(name: text(1))))
        // An existential inside of another.
        #expect(areEqual(Row(label: label(1), content: Circle(name: text(1)) as any Shape as Any, action: {}).content,
                         Circle(name: text(1)) as any Shape as Any))
    }

    @Test func objectsAreComparedByIdentityUnlessTheyOnlyHoldAValue() {
        let model = Model()
        #expect(areEqual(model, model))
        #expect(!areEqual(model, Model()))
        #expect(areEqual(Box(label(1)), Box(label(1))))
        #expect(!areEqual(Box(label(1)), Box(label(2))))
        #expect(areEqual(Weakly(model: model, name: text(1)), Weakly(model: model, name: text(1))))
        #expect(!areEqual(Weakly(model: model, name: text(1)), Weakly(model: nil, name: text(1))))
    }

    // Optimized, each call could have a closure of its own.
    @inline(never) @_optimize(none)
    private func action(_ model: Model, _ label: Label, then next: @escaping () -> Void = {}) -> () -> Void {
        { model.count += label.title.count; next() }
    }

    @inline(never) @_optimize(none)
    private func otherAction(_ model: Model, _ label: Label) -> () -> Void {
        { model.count -= label.title.count }
    }

    @inline(never) @_optimize(none)
    private func counter(from start: Int) -> () -> Void {
        var count = start
        return { count += 1 }
    }

    @inline(never) @_optimize(none)
    private func counter(from start: Int, in model: Model) -> () -> Void {
        var count = start
        return { count += 1; model.count = count }
    }

    /// Makes both values at one place in the code: optimized, two places could wrap the same closure each in its own way.
    @inline(never) @_optimize(none)
    private func isRepeatable<T>(_ make: () -> T) -> Bool {
        var made: [T] = []
        for _ in 0..<2 { made.append(make()) }
        return areEqual(made[0], made[1])
    }

    @Test func closuresAreComparedByTheirFunctionAndCaptures() {
        let model = Model()
        // As a view keeps them.
        func button(_ action: @escaping () -> Void) -> Row<Int> { Row(label: label(1), content: 0, action: action) }
        #expect(areEqual(button(action(model, label(1))), button(action(model, label(1)))))
        #expect(!areEqual(button(action(model, label(1))), button(action(model, label(2)))))
        #expect(!areEqual(button(action(model, label(1))), button(action(Model(), label(1)))))
        #expect(!areEqual(button(action(model, label(1))), button(otherAction(model, label(1)))))
        #expect(areEqual(button(action(model, label(1), then: action(model, label(2)))),
                         button(action(model, label(1), then: action(model, label(2))))))
        #expect(!areEqual(button(action(model, label(1), then: action(model, label(2)))),
                          button(action(model, label(1), then: action(model, label(3))))))
        // As the native graph does: a variable by its value when nothing else is captured, and by identity otherwise.
        #expect(areEqual(button(counter(from: 1)), button(counter(from: 1))))
        #expect(!areEqual(button(counter(from: 1)), button(counter(from: 2))))
        #expect(!areEqual(button(counter(from: 1, in: model)), button(counter(from: 1, in: model))))
        // Generic code wraps the closures it is given.
        #expect(isRepeatable { action(model, label(1)) })
        #expect(!isRepeatable { action(Model(), label(1)) })
    }

    @Test func aLongChainOfValuesDoesNotUseUpTheStack() {
        func chain(_ last: Int) -> Any {
            var value: Any = label(last)
            for _ in 0..<20_000 { value = Box2(value) }
            return value
        }
        let (first, second, third) = (chain(1), chain(1), chain(2))
        #expect(areEqual(first, second))
        #expect(!areEqual(first, third))
        for value in [first, second, third] { Box2.unlink(value) }
    }

    private final class Box2: ComparedByContent {
        var value: Any
        init(_ value: Any) { self.value = value }
        var comparedContent: Any? { value }
        static func unlink(_ value: Any) {
            var next: Any = value
            while let box = next as? Box2 { next = box.value; box.value = 0 }
        }
    }

    @Test func aRuleThatGivesTheSameDoesNotMakeItsReadersRun() {
        final class Runs { var count = 0 }
        let graph = Graph()
        let runs = Runs()
        let model = Model()
        let (number, reader) = Subgraph(graph: graph).apply {
            let number = Attribute(value: 1)
            let row = graph.makeRule { () -> Row<Label> in
                let half = number.value / 10
                return Row(label: label(half), content: label(half), action: action(model, label(half)))
            }
            return (number, graph.makeRule { () -> Int in
                runs.count += 1
                return row.value.label.title.count
            })
        }
        _ = reader.value
        for value in 2...9 { number.value = value; _ = reader.value }
        #expect(runs.count == 1)
        number.value = 10
        _ = reader.value
        #expect(runs.count == 2)
    }
}
