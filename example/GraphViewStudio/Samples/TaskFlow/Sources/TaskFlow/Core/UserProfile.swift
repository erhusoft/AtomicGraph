import Foundation

/// The signed-in user.
struct UserProfile {
    let id: UUID
    var displayName: String
    var email: String
    var timeZone: TimeZone
    var plan: Plan

    /// Whether the user's plan includes a feature.
    func canUse(_ feature: Feature) -> Bool {
        return FeatureGate.isEnabled(feature, for: plan)
    }
}

enum Plan: String, Codable { case free, pro, team }
