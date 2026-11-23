import AppKit
import SwiftUI

/// Reports the NSWindow that hosts this view (and nil when it leaves its window).
struct WindowReader: NSViewRepresentable {
    let onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowReaderNSView {
        let view = WindowReaderNSView()
        view.onWindowChange = onWindowChange
        return view
    }

    func updateNSView(_ nsView: WindowReaderNSView, context: Context) {
        nsView.onWindowChange = onWindowChange
    }
}

final class WindowReaderNSView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}
