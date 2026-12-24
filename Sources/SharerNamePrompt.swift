import UIKit

/// Asks once for the name Discord posts are signed with. Skip (or Save) means never ask again; the menu sheet
/// can still add, change or clear it.
@MainActor
enum SharerNamePrompt {
    static let askedKey = "tydbSharerNameAsked"

    private static var started = false

    /// Waits until nothing is on screen (menu sheet, feedback sheet, a share sheet or alert) and no Save is
    /// running, then shows the prompt. Not a view `.task`: SwiftUI cancels those while the app is launching.
    static func start() {
        guard !started else { return }
        started = true
        Task { await offerWhenFree() }
    }

    private static func offerWhenFree() async {
        while !UserDefaults.standard.bool(forKey: askedKey), SharerName.current == nil {
            if UIApplication.shared.applicationState == .active,
               SaveManager.shared.jobs.allSatisfy(\.isSettled),
               let top = Feedback.topController(), top.presentingViewController == nil {
                present(on: top)
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private static func present(on host: UIViewController) {
        let alert = UIAlertController(
            title: "What's your name?",
            message: "It's added to the Discord post when you share something, so we know who sent it. It's only for logging and isn't linked to memes in tyDB.",
            preferredStyle: .alert)
        let save = UIAlertAction(title: "Save", style: .default) { [weak alert] _ in
            SharerName.save(alert?.textFields?.first?.text)
            UserDefaults.standard.set(true, forKey: askedKey)
        }
        save.isEnabled = false
        alert.addTextField { field in
            field.placeholder = "Name"
            field.textContentType = .givenName
            field.autocapitalizationType = .words
            field.returnKeyType = .done
            field.accessibilityIdentifier = "sharerNameField"
            field.addAction(UIAction { _ in
                save.isEnabled = !SharerName.clean(field.text ?? "").isEmpty
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: "Skip", style: .cancel) { _ in
            UserDefaults.standard.set(true, forKey: askedKey)
        })
        alert.addAction(save)
        alert.preferredAction = save
        host.present(alert, animated: true)
    }
}
