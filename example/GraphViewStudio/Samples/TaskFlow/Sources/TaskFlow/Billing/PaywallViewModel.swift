import Foundation

/// The plans offered on the paywall.
final class PaywallViewModel {
    var selected: ProductID = .proYearly
    var isBuying = false
    var error: AppError?

    /// Buys the selected plan.
    func buy() async {
        isBuying = true
        do { try await SubscriptionStore.shared.purchase(selected) } catch { self.error = AppError.from(error); Toast.show(AppError.from(error)) }
        isBuying = false
    }

    /// Restores purchases.
    func restore() async {
        try? await SubscriptionStore.shared.restore()
    }

    /// The localized price.
    func priceText(for product: ProductID) -> String {
        return product == .proYearly ? "$29.99" : "$3.99"
    }
}
