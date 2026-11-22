import Foundation
import UserNotifications

/// Safely wraps `UNUserNotificationCenter` for Shot Review's 4 SPEC §13 notification events.
/// Strictly guarded so `UNUserNotificationCenter.current()` is never touched outside a bundled `.app`
/// (avoiding crashes in CLI, SwiftPM tests, or unbundled debug runs).
@MainActor
final class NotificationManager {
    private var didRequestAuthorization = false
    private var pendingFixedCountsByFilm: [UUID: (filmName: String, count: Int)] = [:]
    private var fixedFlushTasksByFilm: [UUID: Task<Void, Never>] = [:]

    static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app" && Bundle.main.bundleIdentifier != nil
    }

    func requestAuthorizationIfNeeded() {
        guard Self.isRunningInAppBundle, !didRequestAuthorization else { return }
        didRequestAuthorization = true

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyPreviewReady(filmName: String, shotName: String) {
        post(
            identifier: "preview-ready-\(UUID().uuidString)",
            title: "\(filmName): Preview ready for \(shotName)",
            body: "Open Shot Review to inspect the updated shot."
        )
    }

    func notifyNotesFixed(filmId: UUID, filmName: String, count: Int) {
        guard count > 0 else { return }
        let existing = pendingFixedCountsByFilm[filmId]?.count ?? 0
        pendingFixedCountsByFilm[filmId] = (filmName: filmName, count: existing + count)

        fixedFlushTasksByFilm[filmId]?.cancel()
        fixedFlushTasksByFilm[filmId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.0))
            guard !Task.isCancelled else { return }
            self?.flushPendingFixedNotification(for: filmId)
        }
    }

    func notifyQuestionAsked(filmName: String, questionText: String) {
        post(
            identifier: "claude-question-\(UUID().uuidString)",
            title: "Claude asks on \(filmName)",
            body: questionText
        )
    }

    func notifyFinalRenderDone(filmName: String, shotName: String? = nil) {
        let body: String
        if let shotName, !shotName.isEmpty {
            body = "\(shotName) exported to ProRes 422 HQ."
        } else {
            body = "Final ProRes 422 HQ render finished."
        }
        post(
            identifier: "final-render-\(UUID().uuidString)",
            title: "\(filmName): Final render complete",
            body: body
        )
    }

    private func flushPendingFixedNotification(for filmId: UUID) {
        fixedFlushTasksByFilm.removeValue(forKey: filmId)
        guard let pending = pendingFixedCountsByFilm.removeValue(forKey: filmId),
              pending.count > 0
        else {
            return
        }

        let noun = pending.count == 1 ? "note" : "notes"
        post(
            identifier: "notes-fixed-\(filmId.uuidString)",
            title: "Claude fixed \(pending.count) \(noun) on \(pending.filmName)",
            body: "Click Check Fixes to compare before and after."
        )
    }

    private func post(identifier: String, title: String, body: String) {
        guard Self.isRunningInAppBundle else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
