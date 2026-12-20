import Foundation

public enum VaultHeaderError: Error, Equatable, Sendable {
    /// Kein gültiges JSON oder Felder fehlen.
    case malformed
    case unsupportedVersion(Int)
    case missingPasswordSlot
    case multiplePasswordSlots
    case duplicateSlotID(String)
    /// Salt zu kurz oder gewickelter Schlüssel mit falscher Länge.
    case malformedSlot(id: String)
    /// Falsches Passwort. Ein veränderter Chiffretext im Slot führt zum selben Fehler,
    /// weil AES-GCM beides nicht unterscheiden kann.
    case wrongPassword
    /// Kein Slot lässt sich mit dem Code öffnen: falsch getippt oder schon verbraucht.
    case wrongRecoveryCode
    /// Der Schlüssel gehört nicht zu diesem Header.
    case folderKeyMismatch
    /// Für diesen Ordner ist kein Touch-ID-Slot angelegt.
    case touchIDNotEnabled
    /// Der Touch-ID-Slot lässt sich mit dem Schlüssel nicht öffnen: verändert oder von einem
    /// anderen Mac.
    case touchIDSlotInvalid
}

/// Inhalt von `header.json` im Paket eines gesperrten Ordners.
///
/// Enthält kein Passwort und keinen Schlüssel im Klartext, nur Parameter und gewickelte Slots.
public struct VaultHeader: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1
    static let passwordSlotID = "password"
    /// Obergrenze für Wiederherstellungs-Slots. Ein Satz hat acht Codes. Ein Header von
    /// anderswo mit tausenden Slots kostete sonst je eingetipptem Code tausende Ableitungen.
    public static let maximumRecoverySlots = 32

    public let formatVersion: Int
    public let kdf: KDFParameters
    /// Prüfwert des Ordnerschlüssels, siehe `FolderKey.checkValue`.
    public let keyCheck: Data
    public internal(set) var slots: [KeySlot]
    /// Touch-ID-Slot: der Ordnerschlüssel, gewickelt an einen Schlüssel der Secure Enclave.
    /// Auf einem anderen Mac nutzlos, dort bleiben Passwort und Wiederherstellungscodes.
    public internal(set) var touchID: HardwareWrappedKey?
    /// Kennung des Volumes im Image, gesetzt beim Sperren. Weicht sie später ab, wurde das
    /// Volume gelöscht oder neu formatiert. Fehlt in Paketen aus älteren Versionen.
    public var volumeID: String?

    public var recoverySlots: [KeySlot] {
        slots.filter { $0.kind == .recovery }
    }

    /// Anzahl noch nicht verbrauchter Wiederherstellungscodes.
    public var remainingRecoveryCodes: Int {
        recoverySlots.count
    }

    /// Der eine Passwort-Slot. Fehlt er oder gibt es mehrere, ist der Header ungültig.
    func passwordSlot() throws -> KeySlot {
        let candidates = slots.filter { $0.kind == .password }
        guard let slot = candidates.first else { throw VaultHeaderError.missingPasswordSlot }
        guard candidates.count == 1 else { throw VaultHeaderError.multiplePasswordSlots }
        return slot
    }

    /// Prüft Version, KDF-Parameter und den Aufbau aller Slots.
    public func validate() throws {
        guard formatVersion == Self.currentFormatVersion else {
            throw VaultHeaderError.unsupportedVersion(formatVersion)
        }
        try kdf.validate()
        guard keyCheck.count == FolderKey.byteCount else { throw VaultHeaderError.malformed }
        _ = try passwordSlot()
        guard recoverySlots.count <= Self.maximumRecoverySlots else { throw VaultHeaderError.malformed }

        var seen = Set<String>()
        for slot in slots {
            guard seen.insert(slot.id).inserted else {
                throw VaultHeaderError.duplicateSlotID(slot.id)
            }
            guard slot.salt.count == KDFParameters.saltLength,
                  slot.wrappedKey.count == KeySlot.wrappedKeyLength
            else {
                throw VaultHeaderError.malformedSlot(id: slot.id)
            }
        }
        if let touchID {
            guard !touchID.keyBlob.isEmpty,
                  touchID.ephemeralPublicKey.count == HardwareWrappedKey.publicKeyLength,
                  touchID.sealedSecret.count == KeySlot.wrappedKeyLength
            else {
                throw VaultHeaderError.malformedSlot(id: Self.touchIDSlotID)
            }
        }
    }

    /// JSON für `header.json`. Schlüssel sortiert, damit die Datei stabil bleibt.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Liest und prüft einen Header.
    ///
    /// Die Version wird zuerst allein gelesen. Ein künftiges Format mit anderem Aufbau meldet
    /// sich so als `unsupportedVersion` und nicht als beschädigte Datei.
    public static func decode(_ data: Data) throws -> VaultHeader {
        struct VersionProbe: Decodable {
            let formatVersion: Int
        }

        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(VersionProbe.self, from: data) else {
            throw VaultHeaderError.malformed
        }
        guard probe.formatVersion == currentFormatVersion else {
            throw VaultHeaderError.unsupportedVersion(probe.formatVersion)
        }
        guard let header = try? decoder.decode(VaultHeader.self, from: data) else {
            throw VaultHeaderError.malformed
        }
        try header.validate()
        return header
    }
}
