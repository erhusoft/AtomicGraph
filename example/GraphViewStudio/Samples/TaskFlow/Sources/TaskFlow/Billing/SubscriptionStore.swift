import Foundation

/// The user's plan and its renewal, kept in sync with the App Store.
final class SubscriptionStore {
    static let shared = SubscriptionStore()
    private(set) var plan: Plan = .free
    private(set) var renewsAt: Date?

    /// Reads the current entitlements.
    func refresh() async {
        let receipt = ReceiptValidator.current()
        plan = await ReceiptValidator.plan(from: receipt)
        EventTracker.shared.track(.appOpened)
    }

    /// Buys a plan and unlocks it.
    func purchase(_ product: ProductID) async throws {
        let receipt = try await PurchaseFlow.buy(product)
        plan = await ReceiptValidator.plan(from: receipt)
        PaywallCoordinator.shared.dismiss()
        Toast.show("Welcome to \(plan.rawValue)")
    }

    /// Restores earlier purchases.
    func restore() async throws {
        let receipt = try await PurchaseFlow.restore()
        plan = await ReceiptValidator.plan(from: receipt)
    }

    /// Whether paid features are on.
    var isPro: Bool {
        return plan != .free
    }
}

enum ProductID: String { case proMonthly, proYearly, team }
