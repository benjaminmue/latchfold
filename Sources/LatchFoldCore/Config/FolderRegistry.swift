import Foundation

public enum FolderState: String, Codable, Sendable, CaseIterable {
    case locked
    case unlocked
    /// Nach zu vielen Fehlversuchen vorübergehend gesperrt.
    case blocked
    /// Das Paket ist nicht erreichbar, etwa auf einem ausgeworfenen Laufwerk.
    case offline
}

/// Ein von LatchFold geschützter Ordner.
public struct RegisteredFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var displayName: String
    /// Absoluter Pfad des Ordners in bereinigter Form.
    public var path: String
    /// Security-Scoped Bookmark. Bleibt leer, bis die App sie erzeugt.
    public var bookmark: Data?
    public var state: FolderState
    public var touchIDEnabled: Bool
    /// Zählerstand der Fehlversuche. Liegt mit dem Register in der verschlüsselten Konfiguration.
    public var lockout: LockoutState

    public init(
        id: UUID = UUID(),
        displayName: String,
        path: String,
        bookmark: Data? = nil,
        state: FolderState = .locked,
        touchIDEnabled: Bool = false,
        lockout: LockoutState = LockoutState()
    ) {
        self.id = id
        self.displayName = displayName
        self.path = Self.standardized(path)
        self.bookmark = bookmark
        self.state = state
        self.touchIDEnabled = touchIDEnabled
        self.lockout = lockout
    }

    /// Entfernt `.`, `..` und doppelte Schrägstriche, damit derselbe Ordner nicht zweimal
    /// unter verschiedenen Schreibweisen im Register landet.
    static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

public enum FolderRegistryError: Error, Equatable, Sendable {
    case duplicateID(UUID)
    case duplicatePath(String)
    case unknownFolder(UUID)
}

/// Liste aller geschützten Ordner auf diesem Mac.
public struct FolderRegistry: Codable, Equatable, Sendable {
    public private(set) var folders: [RegisteredFolder]

    public init() {
        folders = []
    }

    public func folder(withID id: UUID) -> RegisteredFolder? {
        folders.first { $0.id == id }
    }

    public func folder(atPath path: String) -> RegisteredFolder? {
        let wanted = RegisteredFolder.standardized(path)
        return folders.first { $0.path == wanted }
    }

    public mutating func register(_ folder: RegisteredFolder) throws {
        try requireFreePath(folder.path, for: folder.id)
        guard self.folder(withID: folder.id) == nil else {
            throw FolderRegistryError.duplicateID(folder.id)
        }
        folders.append(folder)
    }

    /// Ändert einen Eintrag. Die Kennung bleibt, ein neuer Pfad darf keinem anderen Eintrag gehören.
    public mutating func update(_ id: UUID, _ change: (inout RegisteredFolder) -> Void) throws {
        guard let index = folders.firstIndex(where: { $0.id == id }) else {
            throw FolderRegistryError.unknownFolder(id)
        }
        var changed = folders[index]
        change(&changed)
        changed.path = RegisteredFolder.standardized(changed.path)
        try requireFreePath(changed.path, for: id)
        folders[index] = changed
    }

    /// Entfernt einen Eintrag und gibt ihn zurück.
    public mutating func remove(_ id: UUID) throws -> RegisteredFolder {
        guard let index = folders.firstIndex(where: { $0.id == id }) else {
            throw FolderRegistryError.unknownFolder(id)
        }
        return folders.remove(at: index)
    }

    private func requireFreePath(_ path: String, for id: UUID) throws {
        if let owner = folder(atPath: path), owner.id != id {
            throw FolderRegistryError.duplicatePath(path)
        }
    }
}
