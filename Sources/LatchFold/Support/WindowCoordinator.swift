import AppKit
import SwiftUI

/// Hält die offenen Fenster. Solange eines offen ist, erscheint LatchFold im Dock und hat ein
/// Menü. Ohne Fenster läuft die App unsichtbar weiter.
@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private struct Entry {
        let window: NSWindow
        let canClose: () -> Bool
        let onClose: () -> Void
    }

    private var entries: [String: Entry] = [:]

    /// Zeigt ein Fenster. Gibt es unter demselben Kennzeichen schon eines, kommt es nach vorne.
    func show(
        _ identifier: String, title: String, resizable: Bool = false,
        canClose: @escaping () -> Bool = { true }, onClose: @escaping () -> Void = {},
        @ViewBuilder content: () -> some View
    ) {
        if let existing = entries[identifier] {
            bringToFront(existing.window)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.title = title
        window.styleMask = resizable
            ? [.titled, .closable, .miniaturizable, .resizable]
            : [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        entries[identifier] = Entry(window: window, canClose: canClose, onClose: onClose)
        NSApp.setActivationPolicy(.regular)
        bringToFront(window)
    }

    #if DEBUG
        /// Für den Prüfhaken, der das echte Fenster vermisst und abbildet.
        func window(_ identifier: String) -> NSWindow? {
            entries[identifier]?.window
        }
    #endif

    func close(_ identifier: String) {
        entries[identifier]?.window.close()
    }

    private func bringToFront(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func identifier(of sender: Any?) -> String? {
        (sender as? NSWindow)?.identifier?.rawValue
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        identifier(of: sender).flatMap { entries[$0] }?.canClose() ?? true
    }

    func windowWillClose(_ notification: Notification) {
        guard let identifier = identifier(of: notification.object),
              let entry = entries.removeValue(forKey: identifier)
        else { return }
        entry.window.delegate = nil
        entry.window.contentViewController = nil
        entry.onClose()
        if entries.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
