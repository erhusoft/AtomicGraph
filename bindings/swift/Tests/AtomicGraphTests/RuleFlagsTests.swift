import CAtomicGraph
import Testing
@testable import AtomicGraph

/// In which threads a rule can run, and who asks for the main one.
struct RuleFlagsTests {
    private struct Plain: Rule { let of: Attribute<Int>; var value: Int { of.value } }
    private struct Anywhere: Rule { let of: Attribute<Int>; var value: Int { of.value }; static var flags: Flags { [] } }
    private struct Async: StatefulRule {
        typealias Value = [Int]
        let of: Attribute<[Int]>
        static var flags: Flags { .asyncThread }
        mutating func updateValue() { value = of.value }
    }
    private struct List: Rule { let of: Attribute<Int>; var value: [Int] { [of.value] } }
    private struct Copy: Rule { let of: Attribute<[Int]>; var value: [Int] { of.value }; static var flags: Flags { [] } }

    private func state<T>(_ attribute: Attribute<T>) -> UInt32 {
        var state: UInt8 = 0
        atgCheck(atg_attr_get_value_state(attribute.graph.handle, attribute.id, &state))
        return UInt32(state)
    }

    private final class Reading { var asked = 0; let attribute: Attribute<Int>; init(_ attribute: Attribute<Int>) { self.attribute = attribute } }
    /// How many times the main thread is asked for while something is read.
    private func asked(_ attribute: Attribute<Int>) -> Int {
        let reading = Reading(attribute)
        withExtendedLifetime(reading) {
            atgCheck(atg_graph_with_main_thread_handler(attribute.graph.handle, { run, context, raw in
                Unmanaged<Reading>.fromOpaque(raw!).takeUnretainedValue().asked += 1
                run?(context)
            }, { raw in
                _ = Unmanaged<Reading>.fromOpaque(raw!).takeUnretainedValue().attribute.value
            }, Unmanaged.passUnretained(reading).toOpaque()))
        }
        return reading.asked
    }

    @Test func aRuleNeedsTheMainThreadUnlessItSaysOtherwise() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let a = Attribute(value: 1), main = Attribute(Plain(of: a)), anywhere = Attribute(Anywhere(of: a))
            #expect(Plain.flags == .mainThread && Async.flags == .asyncThread)
            #expect(asked(anywhere) == 0 && asked(main) == 1)
            let needs = UInt32(ATG_VALUE_STATE_REQUIRES_MAIN_THREAD.rawValue)
            #expect(state(main) & needs != 0 && state(anywhere) & needs == 0 && state(a) & needs == 0)
            // Neither a closure that maps a value nor a part of one that is calculated need it.
            #expect(asked(graph.makeMap(a) { $0 + 1 }) == 0 && asked(a[keyPath: \.magnitude.trailingZeroBitCount]) == 0)
            #expect(asked(graph.makeRule { a.value }) == 1)
        }
    }

    @Test func referencesOfTheMainThreadGoToWhoReadsThem() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let list = Attribute(List(of: Attribute(value: 1))), copy = Attribute(Copy(of: list)), async = Attribute(Async(of: list))
            #expect(copy.value == [1] && async.value == [1])
            let references = UInt32(ATG_VALUE_STATE_MAIN_REF.rawValue)
            #expect(state(list) & references != 0 && state(copy) & references != 0 && state(async) & references == 0)
        }
    }
}
