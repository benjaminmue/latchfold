import AppKit
import LatchFoldAppKit
import LatchFoldBridge

/// Hört auf alles, was von aussen kommt: Ruhezustand, Bildschirmsperre, Abmelden und die
/// Meldungen der Finder-Erweiterung. Reicht es unverändert an den Dienst weiter.
@MainActor
final class SystemObservers {
    private let service: FolderService
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var timer: Timer?

    /// Abstand, in dem fällige Prüfungen der automatischen Sperre laufen.
    private static let checkInterval: TimeInterval = 5

    init(service: FolderService) {
        self.service = service
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, .willSleep)
        observe(workspace, NSWorkspace.screensDidSleepNotification, .screenLocked)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .screenLocked)
        observe(workspace, NSWorkspace.willPowerOffNotification, .sessionEnding)
        // "Auswerfen" im Finder hängt einen entsperrten Ordner an LatchFold vorbei aus.
        let unmounted = workspace.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
        ) { _ in
            Task { await service.finishExternalUnmounts() }
        }
        tokens.append((workspace, unmounted))
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked)
        observeFinder(distributed)
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { _ in
            Task { await service.runDueChecks() }
        }
    }

    func stop() {
        timer?.invalidate()
        tokens.forEach { $0.center.removeObserver($0.token) }
        tokens = []
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: SystemEvent) {
        let service = service
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { await service.handle(event) }
        }
        tokens.append((center, token))
    }

    /// Die Erweiterung läuft in der Sandbox und kann nur einen Text mitschicken.
    private func observeFinder(_ center: DistributedNotificationCenter) {
        let service = service
        let name = Notification.Name(FinderMessage.notificationName)
        let token = center.addObserver(forName: name, object: nil, queue: .main) { notification in
            guard let text = notification.object as? String, let message = FinderMessage(encoded: text)
            else { return }
            Task { await service.handle(message) }
        }
        tokens.append((center, token))
    }
}

extension FolderStateBroadcast {
    /// Schickt die Liste der entsperrten Ordner an die Finder-Erweiterung.
    func post() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(Self.notificationName), object: nil, userInfo: userInfo, deliverImmediately: true
        )
    }
}
