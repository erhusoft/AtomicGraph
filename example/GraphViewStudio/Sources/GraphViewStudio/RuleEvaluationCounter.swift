import Foundation

/// Counts how many times each rule re-evaluates. Every rule records itself at the top of its `value`, so the counts
/// come from the app's own wiring: the AttributeGraph engine is not touched.
///
/// Rules run on the main actor, which is also where the counts are read, so the counter needs no locking.
final class RuleEvaluationCounter {
    private(set) var counts: [String: Int] = [:]
    private(set) var total = 0

    func record(_ rule: String) {
        counts[rule, default: 0] += 1
        total += 1
    }

    func count(_ rule: String) -> Int { counts[rule, default: 0] }

    func reset() {
        counts.removeAll()
        total = 0
    }
}
