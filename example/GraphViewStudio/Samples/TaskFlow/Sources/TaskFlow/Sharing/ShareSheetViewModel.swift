import Foundation

/// The share sheet of a project.
final class ShareSheetViewModel {
    let project: Project
    var email = ""
    private(set) var members: [Member] = []

    /// Reads the members.
    func load() async {
        members = (try? await ShareService.shared.members(of: project)) ?? []
    }

    /// Invites the typed email.
    func sendInvite() async {
        do { try await ShareService.shared.invite(email: email, to: project); Toast.show("Invitation sent") }
        catch { Toast.show(AppError.from(error)) }
        await load()
    }

    /// The invite link.
    func copyLink() -> URL {
        return InviteLink.make(for: project)
    }
}
