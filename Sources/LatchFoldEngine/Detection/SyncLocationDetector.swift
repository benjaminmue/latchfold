import Foundation
import LatchFoldCore

/// Dienste, die Ordner mit einer Cloud abgleichen.
public enum SyncService: String, Sendable, CaseIterable {
    case iCloudDrive
    case dropbox
    case oneDrive
    case googleDrive
    /// Ein Abgleich, den macOS meldet oder dessen Ordner bekannt ist, ohne dass LatchFold den
    /// Dienst beim Namen kennt: Box, Nextcloud und jeder andere File Provider.
    case other
}

/// Erkennt, ob ein Ordner in einem abgeglichenen Bereich liegt. Solche Ordner sperrt LatchFold nicht.
///
/// Der Abgleich ändert Dateien, während sie gesperrt werden, und legt beim Umbenennen
/// Konfliktkopien an. Ein Image in einem solchen Bereich kommt zudem halb abgeglichen an.
///
/// Gefragt wird zuerst das System, für den Ordner und jeden Ordner darüber: die Kennung des
/// File Providers und die Angabe, ob der Eintrag in iCloud liegt. Beides trägt auch
/// `~/Documents` und `~/Desktop`, wenn "Schreibtisch und Dokumente" in iCloud Drive liegen,
/// obwohl ihr Pfad nichts davon zeigt. Dazu kommen die festen Orte unter dem Benutzerordner.
///
/// Nicht erkannt wird ein Abgleich, der sich bei macOS nicht anmeldet und einen frei gewählten
/// Ordner benutzt, etwa Syncthing. Ebenso wenig ein Ordner, der einen abgeglichenen Bereich
/// enthält: die festen Bereiche liegen in der Library oder direkt im Benutzerordner, und beide
/// sperrt LatchFold ohnehin nicht. Offen bleibt damit nur ein Bereich an einem selbst
/// gewählten Ort weiter unten.
public struct SyncLocationDetector: Sendable {
    /// Erweitertes Attribut, mit dem macOS den Bereich eines File Providers markiert. Auch
    /// `~/Documents` und `~/Desktop` tragen es, wenn sie in iCloud Drive liegen.
    static let domainAttributeName = "com.apple.file-provider-domain-id"

    private let home: URL
    private let domainIdentifier: @Sendable (URL) -> String?
    private let isUbiquitous: @Sendable (URL) -> Bool

    /// - Parameters:
    ///   - home: Benutzerordner. Die festen Orte gelten nur darunter.
    ///   - domainIdentifier: Liest die Kennung des File Providers eines Ordners.
    ///   - isUbiquitous: Fragt das System, ob ein Ordner in iCloud liegt.
    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        domainIdentifier: @escaping @Sendable (URL) -> String? = SyncLocationDetector.readDomainIdentifier,
        isUbiquitous: @escaping @Sendable (URL) -> Bool = SyncLocationDetector.readIsUbiquitous
    ) {
        self.home = URL(fileURLWithPath: FolderPath.resolved(home))
        self.domainIdentifier = domainIdentifier
        self.isUbiquitous = isUbiquitous
    }

    /// Der Dienst, in dessen Bereich `folder` liegt, oder `nil`. Symbolische Links sind vorher
    /// aufgelöst: es zählt der Ort, an dem der Ordner wirklich liegt.
    public func service(for folder: URL) -> SyncService? {
        var current = URL(fileURLWithPath: FolderPath.resolved(folder))
        let homeComponents = home.pathComponents
        // Vom Ordner aufwärts bis unter die Wurzel.
        while current.pathComponents.count > 1 {
            let components = current.pathComponents
            let relative = components.count > homeComponents.count && components.starts(with: homeComponents)
                ? Array(components.dropFirst(homeComponents.count)) : []
            if let service = Self.service(forRelativePath: relative)
                ?? domainIdentifier(current).flatMap(Self.service(forDomainIdentifier:))
                ?? (isUbiquitous(current) ? .iCloudDrive : nil)
            {
                return service
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    /// Ordner direkt im Benutzerordner, die ein Dienst ohne File Provider dort anlegt.
    private static let otherFolderNames: Set<String> = ["Nextcloud", "ownCloud", "MEGA"]

    /// Bekannte Orte unter dem Benutzerordner.
    static func service(forRelativePath components: [String]) -> SyncService? {
        switch components.count {
        case 1:
            let name = components[0]
            if name == "Dropbox" || name.hasPrefix("Dropbox ") { return .dropbox }
            if name == "OneDrive" || name.hasPrefix("OneDrive -") { return .oneDrive }
            if name == "Google Drive" { return .googleDrive }
            return otherFolderNames.contains(name) ? .other : nil
        case 2 where components == ["Library", "Mobile Documents"]:
            return .iCloudDrive
        case 3 where Array(components.prefix(2)) == ["Library", "CloudStorage"]:
            // Hier legt macOS den Bereich jedes File Providers an, auch den unbekannter Dienste.
            return service(forDomainIdentifier: components[2])
        default:
            return nil
        }
    }

    /// Ordnet die Kennung eines File Providers oder den Namen seines Ordners unter
    /// `~/Library/CloudStorage` einem Dienst zu. Jede Kennung steht für einen Abgleich, auch
    /// eine unbekannte. Nur eine leere nicht.
    static func service(forDomainIdentifier identifier: String) -> SyncService? {
        let lowered = identifier.lowercased()
        if lowered.contains("clouddocs") || lowered.contains("icloud") { return .iCloudDrive }
        if lowered.contains("dropbox") { return .dropbox }
        if lowered.contains("onedrive") { return .oneDrive }
        if lowered.contains("google") { return .googleDrive }
        return identifier.isEmpty ? nil : .other
    }

    /// Fragt das System, ob der Ordner in iCloud liegt (`URLResourceKey.isUbiquitousItemKey`).
    public static func readIsUbiquitous(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false
    }

    /// Liest das Attribut vom Dateisystem.
    public static func readDomainIdentifier(of folder: URL) -> String? {
        let length = getxattr(folder.path, domainAttributeName, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        let read = getxattr(folder.path, domainAttributeName, &bytes, length, 0, 0)
        guard read > 0 else { return nil }
        return String(decoding: bytes.prefix(read), as: UTF8.self)
    }
}
