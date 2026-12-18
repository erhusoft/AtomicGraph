import SwiftUI

/// The plans, with buy and restore.
struct PaywallScreen: View {
    @State var model = PaywallViewModel()

    var body: some View {
        VStack {
            Picker("Plan", selection: $model.selected) {
                Text(model.priceText(for: .proMonthly)).tag(ProductID.proMonthly)
                Text(model.priceText(for: .proYearly)).tag(ProductID.proYearly)
            }
            Button(action: { Task { await model.buy() } }) {
                Text("Subscribe")
            }
            .disabled(model.isBuying)
            Button("Restore purchases") { Task { await model.restore() } }
            Button("Not now") { PaywallCoordinator.shared.dismiss() }
        }
        .onAppear { EventTracker.shared.track(.appOpened) }
    }
}
