import Foundation
import LatchFoldCore

/// Dienste, die Ordner mit einer Cloud abgleichen.
public enum SyncService: String, Sendable, CaseIterable {
    case iCloudDrive
    case dropbox
    case oneDrive
    case googleDrive
}

/// Erkennt, ob ein Ordner in einem abgeglichenen Bereich liegt.
///
/// Ein eingehängtes Image gleicht sich schlecht ab, und der erste Zugriff kann hinter einem
/// Dialog des Systems warten. Die Oberfläche warnt deshalb vor dem Sperren solcher Ordner.
public struct SyncLocationDetector: Sendable {
    /// Erweitertes Attribut, mit dem macOS den Bereich eines File Providers markiert. Auch
    /// `~/Documents` und `~/Desktop` tragen es, wenn sie in iCloud Drive liegen.
    static let domainAttributeName = "com.apple.file-provider-domain-id"

    private let home: URL
    private let domainIdentifier: @Sendable (URL) -> String?

    /// - Parameters:
    ///   - home: Benutzerordner. Nur darunter wird gesucht.
    ///   - domainIdentifier: Liest die Kennung des File Providers eines Ordners.
    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        domainIdentifier: @escaping @Sendable (URL) -> String? = SyncLocationDetector.readDomainIdentifier
    ) {
        self.home = URL(fileURLWithPath: FolderPath.resolved(home))
        self.domainIdentifier = domainIdentifier
    }

    /// Der Dienst, in dessen Bereich `folder` liegt, oder `nil`.
    public func service(for folder: URL) -> SyncService? {
        var current = URL(fileURLWithPath: FolderPath.resolved(folder))
        let homeComponents = home.pathComponents
        // Vom Ordner aufwärts bis unter den Benutzerordner.
        while current.pathComponents.count > homeComponents.count,
              Array(current.pathComponents.prefix(homeComponents.count)) == homeComponents
        {
            let relative = Array(current.pathComponents.dropFirst(homeComponents.count))
            if let service = Self.service(forRelativePath: relative)
                ?? domainIdentifier(current).flatMap(Self.service(forDomainIdentifier:))
            {
                return service
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    /// Bekannte Orte unter dem Benutzerordner.
    static func service(forRelativePath components: [String]) -> SyncService? {
        switch components.count {
        case 1:
            let name = components[0]
            if name == "Dropbox" || name.hasPrefix("Dropbox ") { return .dropbox }
            if name == "OneDrive" || name.hasPrefix("OneDrive -") { return .oneDrive }
            if name == "Google Drive" { return .googleDrive }
            return nil
        case 2 where components == ["Library", "Mobile Documents"]:
            return .iCloudDrive
        case 3 where Array(components.prefix(2)) == ["Library", "CloudStorage"]:
            return service(forDomainIdentifier: components[2])
        default:
            return nil
        }
    }

    /// Ordnet die Kennung eines File Providers oder den Namen seines Ordners unter
    /// `~/Library/CloudStorage` einem Dienst zu.
    static func service(forDomainIdentifier identifier: String) -> SyncService? {
        let lowered = identifier.lowercased()
        if lowered.contains("clouddocs") || lowered.contains("icloud") { return .iCloudDrive }
        if lowered.contains("dropbox") { return .dropbox }
        if lowered.contains("onedrive") { return .oneDrive }
        if lowered.contains("google") { return .googleDrive }
        return nil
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
