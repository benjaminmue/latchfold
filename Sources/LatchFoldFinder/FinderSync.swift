import Cocoa
import FinderSync
import LatchFoldBridge

/// Finder-Erweiterung: Kontextmenü, Badge für entsperrte Ordner, Meldung der Sichtbarkeit.
///
/// Sie entscheidet nichts. Jeder Menüklick wird zu einer URL an die App, die Pfad und Aktion
/// prüft und selbst nach Passwort oder Touch ID fragt.
@objc(FinderSync)
final class FinderSync: FIFinderSync {
    private var state = FinderState()

    /// Zuschlag auf das Kennzeichen eines Menüeintrags, wenn das Menü dem Fensterhintergrund gilt.
    private static let containerTagOffset = 100
    /// Abstand, nach dem die Badges ein zweites Mal gesetzt werden.
    private static let badgeRepeatDelay: TimeInterval = 1.5

    override init() {
        super.init()
        let controller = FIFinderSyncController.default()
        controller.setBadgeImage(Self.unlockedBadge, label: Self.text("badge.unlocked"),
                                 forBadgeIdentifier: FinderState.unlockedBadgeIdentifier)
        controller.directoryURLs = Self.directories(of: state)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(stateChanged(_:)),
            name: BridgeChannel.current.folderStateName, object: nil
        )
        post(.hello)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func stateChanged(_ notification: Notification) {
        guard let broadcast = FolderStateBroadcast(userInfo: notification.userInfo) else { return }
        apply(broadcast)
    }

    private func apply(_ broadcast: FolderStateBroadcast) {
        let previous = state
        state = FinderState(unlockedPaths: broadcast.unlockedPaths)
        if state != previous {
            // Nach jedem Einhängen neu setzen, erst ohne und dann mit den Einhängepunkten. Dieselbe
            // Liste noch einmal zu setzen genügt nicht, Finder meldet das neue Volume sonst nicht.
            let controller = FIFinderSyncController.default()
            controller.directoryURLs = Self.directories(of: FinderState())
            controller.directoryURLs = Self.directories(of: state)
        }
        setBadges(state.badgeUpdates(since: previous))
        // Kurz nach dem Einhängen noch einmal: Finder kennt den Eintrag dann sicher.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(repeatBadges), object: nil)
        perform(#selector(repeatBadges), with: nil, afterDelay: Self.badgeRepeatDelay)
    }

    @objc private func repeatBadges() {
        setBadges(state.badgeUpdates(since: state))
    }

    private func setBadges(_ updates: [(path: String, identifier: String)]) {
        for update in updates {
            FIFinderSyncController.default().setBadgeIdentifier(update.identifier, for: URL(fileURLWithPath: update.path))
        }
    }

    override func beginObservingDirectory(at url: URL) {
        reportVisibility(of: url, isVisible: true)
    }

    override func endObservingDirectory(at url: URL) {
        reportVisibility(of: url, isVisible: false)
    }

    /// Finder fragt für jeden sichtbaren Eintrag. Alles ausser entsperrten Ordnern kehrt sofort zurück.
    override func requestBadgeIdentifier(for url: URL) {
        guard let badge = state.badgeIdentifier(forPath: url.path) else { return }
        FIFinderSyncController.default().setBadgeIdentifier(badge, for: url)
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        #if DEBUG
            // Die Erweiterung des Prüf-Builds beweist nur, dass Finder sie lädt. Ihr Menü stünde
            // neben dem der installierten App, und ihre URLs kämen bei dieser an.
            return nil
        #else
            return releaseMenu(for: menuKind)
        #endif
    }

    private func releaseMenu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems || menuKind == .contextualMenuForContainer,
              let target = Self.target(for: menuKind)
        else { return nil }
        let actions = state.menuActions(forPath: target.path, isDirectory: target.hasDirectoryPath)
        guard !actions.isEmpty else { return nil }
        let menu = NSMenu(title: "")
        let offset = menuKind == .contextualMenuForContainer ? Self.containerTagOffset : 0
        for action in actions {
            let item = menu.addItem(withTitle: Self.text(action.titleKey), action: #selector(menuItemChosen(_:)), keyEquivalent: "")
            item.tag = offset + (BridgeAction.allCases.firstIndex(of: action) ?? 0)
            item.image = NSImage(systemSymbolName: Self.symbolName(for: action), accessibilityDescription: nil)
        }
        return menu
    }

    /// Finder liefert beim Klick eine Kopie des Eintrags, die nur Titel, Bild und Kennzeichen
    /// behält. Aktion und Art des Menüs stecken deshalb im Kennzeichen, das Ziel wird neu erfragt.
    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        let isContainer = sender.tag >= Self.containerTagOffset
        let index = sender.tag - (isContainer ? Self.containerTagOffset : 0)
        guard BridgeAction.allCases.indices.contains(index),
              let target = Self.target(for: isContainer ? .contextualMenuForContainer : .contextualMenuForItems),
              let url = BridgeRequest(action: BridgeAction.allCases[index], path: target.path).url
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open(url, configuration: configuration)
    }

    private func reportVisibility(of url: URL, isVisible: Bool) {
        guard let message = state.visibilityMessage(forPath: url.path, isVisible: isVisible) else { return }
        post(message)
    }

    private func post(_ message: FinderMessage) {
        DistributedNotificationCenter.default().postNotificationName(
            BridgeChannel.current.finderMessageName, object: message.encoded, userInfo: nil,
            deliverImmediately: true
        )
    }

    /// Genau ein ausgewählter Eintrag, oder der Ordner des Fensters beim Klick auf den Hintergrund.
    private static func target(for menuKind: FIMenuKind) -> URL? {
        let controller = FIFinderSyncController.default()
        if menuKind == .contextualMenuForItems {
            let selected = controller.selectedItemURLs() ?? []
            return selected.count == 1 ? selected[0] : nil
        }
        return controller.targetedURL()
    }

    private static func directories(of state: FinderState) -> Set<URL> {
        Set(state.watchedDirectories.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    private static func symbolName(for action: BridgeAction) -> String {
        switch action {
        case .lock, .lockNow: "lock"
        case .changePassword: "key"
        case .newRecoveryCodes: "list.bullet.rectangle"
        case .removeProtection: "lock.slash"
        }
    }

    private static func text(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    /// Grünes offenes Schloss. Fällt auf das Statussymbol des Systems zurück.
    private static var unlockedBadge: NSImage {
        let configuration = NSImage.SymbolConfiguration(paletteColors: [.systemGreen])
        return NSImage(systemSymbolName: "lock.open.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) ?? NSImage(named: NSImage.statusAvailableName) ?? NSImage()
    }
}
