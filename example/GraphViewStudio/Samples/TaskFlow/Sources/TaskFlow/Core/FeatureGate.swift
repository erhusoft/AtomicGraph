import Foundation

/// Which features each plan includes, with remote overrides.
enum FeatureGate {
    /// Checks the plan, then any remote flag.
    static func isEnabled(_ feature: Feature, for plan: Plan) -> Bool {
        if let remote = RemoteFlags.shared.value(for: feature.rawValue) { return remote }
        return feature.minimumPlan.rawValue <= plan.rawValue
    }
}

enum Feature: String { case sync, sharing, reminders, insights, aiSuggestions
    var minimumPlan: Plan { .free }
}
