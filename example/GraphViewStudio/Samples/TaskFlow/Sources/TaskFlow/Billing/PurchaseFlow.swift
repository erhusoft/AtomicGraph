import Foundation

/// Talks to StoreKit.
enum PurchaseFlow {
    /// Starts a purchase.
    static func buy(_ product: ProductID) async throws -> Data {
        return Data(product.rawValue.utf8)
    }

    /// Restores purchases.
    static func restore() async throws -> Data {
        return Data()
    }
}
