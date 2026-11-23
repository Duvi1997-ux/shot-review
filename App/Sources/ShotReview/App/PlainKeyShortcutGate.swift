import AppKit

/// Decides whether the plain-key menu shortcuts (Space, arrows, n, 1-5, I, O, Esc) may act (M7).
///
/// A menu item's key equivalent is matched before the key reaches the focused view. A *disabled*
/// item doesn't match, so AppKit hands the key on to the first responder: the note field gets its
/// space, a sheet gets its Esc and arrow keys. This watches the main window and reports `true` only
/// while it is the key window, has no sheet attached and no text is being edited in it. Another
/// window being key (Settings, an alert, an open panel, a sheet) also reports `false`.
@MainActor
final class PlainKeyShortcutGate {
    private weak var window: NSWindow?
    private var notificationTokens: [NSObjectProtocol] = []
    private var firstResponderObservation: NSKeyValueObservation?
    private var mouseDownMonitor: Any?
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        // A click anywhere in the main window that isn't on a text field ends typing, as in other Mac
        // apps: the note field would otherwise keep the keyboard and Space, the arrows, N and 1-5 would
        // stay off until Duvan found something that takes focus away.
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                self?.endTypingIfClickedOutsideText(event)
            }
            return event
        }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.willBeginSheetNotification,
            NSWindow.didEndSheetNotification,
        ]
        // Any window: a sheet, alert or the Settings window becoming key matters too.
        notificationTokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.update()
                }
            }
        }
    }

    isolated deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        if let mouseDownMonitor {
            NSEvent.removeMonitor(mouseDownMonitor)
        }
    }

    private func endTypingIfClickedOutsideText(_ event: NSEvent) {
        guard let window, event.window === window, window.firstResponder is NSText,
              let contentView = window.contentView
        else { return }
        let point = contentView.convert(event.locationInWindow, from: nil)
        var view = contentView.hitTest(point)
        while let current = view {
            if current is NSText || current is NSTextField { return }
            view = current.superview
        }
        window.makeFirstResponder(nil)
    }

    func attach(to window: NSWindow?) {
        guard window !== self.window else { return }
        self.window = window
        // `firstResponder` is KVO compliant; it changes when a text field starts or ends editing.
        firstResponderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.update()
            }
        }
        update()
    }

    private func update() {
        guard let window else {
            onChange(false)
            return
        }
        let isEditingText = window.firstResponder is NSText
        onChange(window.isKeyWindow && window.attachedSheet == nil && !isEditingText)
    }
}
