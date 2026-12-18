import Foundation

/// Shows the paywall when a free user reaches a paid feature.
final class PaywallCoordinator {
    static let shared = PaywallCoordinator()
    private(set) var isShown = false

    /// Shows the paywall when the plan lacks the feature.
    func gate(_ feature: Feature, profile: UserProfile) -> Bool {
        if profile.canUse(feature) { return true }
        present(for: feature)
        return false
    }

    /// Opens the paywall.
    func present(for feature: Feature) {
        isShown = true
        EventTracker.shared.track(.appOpened)
        Router.shared.present(PaywallScreen())
    }

    /// Closes it.
    func dismiss() {
        isShown = false
        Router.shared.dismiss()
    }
}
