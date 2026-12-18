import SwiftUI

/// The sign-in screen.
struct LoginScreen: View {
    @State var model = LoginViewModel()

    var body: some View {
        VStack(spacing: 16) {
            TextField("Email", text: $model.email)
                .onSubmit { focusPassword() }
            SecureField("Password", text: $model.password)
                .onSubmit { Task { await model.submit() } }
            Button("Sign in") {
                guard model.validate() else {
                    Toast.show("Check your email and password")
                    return
                }
                Task { await model.submit() }
            }
            Button("Forgot password?") { AppCoordinator.shared.open(URL(string: "taskflow://reset")!) }
        }
        .onAppear { EventTracker.shared.track(.appOpened) }
    }

    func focusPassword() {}
}
