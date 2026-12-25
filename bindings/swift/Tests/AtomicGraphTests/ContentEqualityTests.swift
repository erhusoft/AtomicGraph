@testable import AtomicGraph
import Foundation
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
        // Optimized, each call could have a closure of its own.
        @inline(never) @_optimize(none) func action(_ title: String) -> () -> Void { { _ = title.count } }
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

    @Test func valuesThatHaveOthersOfTheirTypeAreComparedWhole() {
        struct Tree { var title: String; var children: [Tree] }
        struct Bush { var children: [Bush]; var title: String }
        struct Reference { var model: Model }
        func tree(_ last: Int) -> Tree {
            Tree(title: text(1), children: [Tree(title: text(2), children: []), Tree(title: text(last), children: [])])
        }
        func bush(_ last: Int) -> Bush {
            Bush(children: [Bush(children: [], title: text(2)), Bush(children: [], title: text(last))], title: text(1))
        }
        // Whichever of the type and its array is seen first.
        #expect(areEqual(tree(3), tree(3)))
        #expect(!areEqual(tree(3), tree(4)))
        #expect(areEqual([bush(3)], [bush(3)]))
        #expect(!areEqual([bush(3)], [bush(4)]))
        #expect(areEqual(bush(3), bush(3)))
        let model = Model()
        #expect(areEqual([Reference(model: model)], [Reference(model: model)]))
        #expect(!areEqual([Reference(model: model)], [Reference(model: Model())]))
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

    // MARK: - Comparison modes

    /// Equal by the number only.
    private struct Tagged: Equatable {
        var number: Int
        var tag: String
        static func == (lhs: Tagged, rhs: Tagged) -> Bool { lhs.number == rhs.number }
    }

    /// The same, and plain.
    private struct Plain: Equatable {
        var number: Int
        var tag: Int
        static func == (lhs: Plain, rhs: Plain) -> Bool { lhs.number == rhs.number }
    }

    private struct Holding<Content> { var content: Content; var number = 1 }

    private protocol First: AnyObject {}
    private protocol Second {}
    private protocol Third {}
    private final class All: First, Second, Third, Equatable {
        static func == (lhs: All, rhs: All) -> Bool { true }
    }

    private final class Named: NSObject {
        let name: String
        init(_ name: String) { self.name = name }
        override func isEqual(_ object: Any?) -> Bool { (object as? Named)?.name == name }
    }

    /// Whether they are the same in each of the four modes, from the one that goes by bytes to the one that always uses `==`.
    private func modes<T>(_ lhs: T, _ rhs: T) -> [Bool] {
        (0...3).map { compareValues(lhs, rhs, options: [.init(rawValue: $0), .fetchLayoutsSynchronously]) }
    }

    @Test func theModeSaysWhichEqualityCounts() {
        #expect(modes(Holding(content: text(1)), Holding(content: text(1))) == [false, false, true, true])
        #expect(modes(Holding(content: text(1)), Holding(content: text(2))) == [false, false, false, false])
        #expect(modes(Holding(content: Tagged(number: 1, tag: "a")), Holding(content: Tagged(number: 1, tag: "b")))
            == [false, false, true, true])
        // The `==` of plain values only counts in the last mode, also inside of others.
        #expect(modes(Plain(number: 1, tag: 1), Plain(number: 1, tag: 2)) == [false, false, false, true])
        #expect(modes(Holding(content: Plain(number: 1, tag: 1)), Holding(content: Plain(number: 1, tag: 2)))
            == [false, false, false, true])
        #expect(modes((text(1), Plain(number: 1, tag: 1)), (text(1), Plain(number: 1, tag: 2)))
            == [false, false, false, true])
        #expect(modes(Holding(content: 0.0), Holding(content: -0.0)) == [false, false, false, true])
        // One that is not equal to itself.
        #expect(modes(Holding(content: Double.nan), Holding(content: Double.nan)) == [true, true, true, false])
        #expect(modes(Holding(content: Double.nan as Any), Holding(content: Double.nan)) == [true, true, true, false])
        // What an existential has is only looked for from the second mode on.
        #expect(modes(Holding(content: (1, 2, 3, 4) as Any), Holding(content: (1, 2, 3, 4) as Any))
            == [false, true, true, true])
    }

    @Test func theBytesBetweenPropertiesDoNotCount() {
        struct Gap { var small: UInt8; var number: Int }
        struct TextGap { var small: UInt8; var title: String }
        func areSame<T>(_ value: T) -> [Bool] {
            let values = UnsafeMutablePointer<T>.allocate(capacity: 2)
            defer { values.deinitialize(count: 2); values.deallocate() }
            for (index, byte) in [UInt8(0x11), 0xFF].enumerated() {
                (values + index).initialize(to: value)
                for offset in 1..<8 {
                    (UnsafeMutableRawPointer(values + index) + offset).storeBytes(of: byte, as: UInt8.self)
                }
            }
            return [.bitwise, .indirect, .equatableUnlessPOD, .equatableAlways].map {
                ContentEquality.areEqual(T.self, values, values + 1, mode: $0)
            }
        }
        #expect(areSame(Gap(small: 1, number: 2)) == [true, true, true, true])
        #expect(areSame(TextGap(small: 1, title: text(1))) == [true, true, true, true])
        #expect(!areEqual(Gap(small: 1, number: 2), Gap(small: 1, number: 3)))
        #expect(!areEqual(Gap(small: 1, number: 2), Gap(small: 2, number: 2)))
    }

    @Test func anExistentialOfAClassHasAnObjectAndNoType() {
        // As big as one with a place for a value and its type.
        typealias Every = any First & Second & Third
        #expect(MemoryLayout<Every>.size == MemoryLayout<Any>.size)
        let all: Every = All()
        #expect(modes(all, all) == [true, true, true, true])
        #expect(modes(all, All()) == [false, false, true, true])
        #expect(modes(Holding(content: all), Holding(content: all)) == [true, true, true, true])
        struct Failure: Error { var title: String }
        let error: any Error = Failure(title: text(1))
        #expect(modes(error, error) == [true, true, true, true])
        #expect(haveSameContent(error, Failure(title: text(1))))
        #expect(!haveSameContent(error, Failure(title: text(2))))
    }

    @Test func objectsOfObjectiveCAreThemselves() {
        let named = Named("a")
        #expect(modes(named, named) == [true, true, true, true])
        #expect(modes(named, Named("a")) == [false, false, false, false])
        #expect(modes(Holding(content: named), Holding(content: Named("a"))) == [false, false, false, false])
    }

    /// Its storage is an object that takes any other for equal.
    @Test func aContiguousArrayOfValuesWithoutEqualityIsOnlyItself() {
        let labels = ContiguousArray([label(1)])
        #expect(modes(labels, labels) == [true, true, true, true])
        #expect(modes(labels, ContiguousArray([label(2)])) == [false, false, false, false])
        #expect(!haveSameContent(Holding(content: labels), Holding(content: ContiguousArray([label(2)]))))
        let graph = Graph()
        let input = graph.rootSubgraph.apply { Attribute(value: labels) }
        #expect(!input.setValue(labels))
        #expect(input.setValue(ContiguousArray([label(2)])))
        #expect(input.value[0].title == text(2))
    }

    /// As the native `AGCompareValues`; a graph also finds the content of an array.
    @Test func anArrayWithoutEqualityIsOnlyItselfForCompareValues() {
        let labels = [label(1)]
        #expect(modes(labels, labels) == [true, true, true, true])
        #expect(modes(labels, [label(1)]) == [false, false, false, false])
        #expect(haveSameContent(labels, [label(1)]))
        #expect(modes([text(1)], [text(1)]) == [false, false, true, true])
    }

    @Test func onlyTheFirstValuesOfATypeInAProgramGoByTheirBytes() {
        struct New { var title: String }
        struct Other { var title: Any }
        func changes<T>(_ make: () -> T) -> [Bool] {
            let graph = Graph()
            defer { withExtendedLifetime(graph) {} }
            let input = graph.rootSubgraph.apply { Attribute(value: make()) }
            return (0..<3).map { _ in input.setValue(make()) }
        }
        #expect(changes { New(title: text(1)) } == [true, false, false])
        #expect(changes { New(title: text(1)) } == [false, false, false])
        // Each mode has its own, and what an existential has is another type.
        #expect(!compareValues(New(title: text(1)), New(title: text(1)), options: .init(mode: .equatableUnlessPOD)))
        #expect(compareValues(New(title: text(1)), New(title: text(1)), options: .init(mode: .equatableUnlessPOD)))
        struct Inner { var title: String }
        #expect(changes { Other(title: Inner(title: text(1))) } == [true, true, false])
        #expect(changes { Other(title: Inner(title: text(1))) } == [false, false, false])
    }

    @Test func anInputUsesThePlainEqualityAndARuleDoesNot() {
        final class Runs { var count = 0 }
        let runs = Runs()
        let graph = Graph()
        let (input, reader) = graph.rootSubgraph.apply {
            let input = Attribute(value: 1)
            let plain = graph.makeRule { Holding(content: Plain(number: 1, tag: input.value)) }
            return (input, graph.makeRule { () -> Int in runs.count += 1; return plain.value.content.tag })
        }
        #expect(reader.value == 1)
        input.value = 2
        #expect(reader.value == 2 && runs.count == 2)

        let held = graph.rootSubgraph.apply { Attribute(value: Holding(content: Plain(number: 1, tag: 1))) }
        _ = held.setValue(Holding(content: Plain(number: 2, tag: 1)))
        #expect(!held.setValue(Holding(content: Plain(number: 2, tag: 2))))
        #expect(held.value.content.tag == 1)
    }

    @Test func aRuleThatGivesTheSameDoesNotMakeItsReadersRun() {
        final class Runs { var count = 0 }
        let graph = Graph()
        let runs = Runs()
        let model = Model()
        // The first ones of a type that a graph compares go by their bytes.
        func row() -> Row<Label> { Row(label: label(0), content: label(0), action: action(model, label(0))) }
        #expect(haveSameContent(row(), row()))
        let (number, reader) = graph.rootSubgraph.apply {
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
