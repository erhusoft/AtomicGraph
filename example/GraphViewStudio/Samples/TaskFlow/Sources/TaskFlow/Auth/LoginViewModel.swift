import Foundation

/// State of the sign-in screen.
final class LoginViewModel {
    var email = ""
    var password = ""
    var isLoading = false
    var error: AppError?

    /// Validates and signs in.
    func submit() async {
        guard validate() else { return }
        isLoading = true
        do { _ = try await AuthService.shared.signIn(email: email, password: password); AppCoordinator.shared.showHome() }
        catch { self.error = AppError.from(error) }
        isLoading = false
    }

    /// Checks the email and password.
    func validate() -> Bool {
        return email.contains("@") && password.count >= 8
    }
}
