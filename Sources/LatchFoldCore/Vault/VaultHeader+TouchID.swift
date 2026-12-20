import Foundation

extension VaultHeader {
    static let touchIDSlotID = "touchid"

    /// Legt den Touch-ID-Slot an oder ersetzt ihn. `keys` erzeugt dafür einen neuen Schlüssel,
    /// produktiv in der Secure Enclave mit Bindung an die aktuellen Fingerabdrücke.
    public mutating func enableTouchID(folderKey: FolderKey, keys: some KeyAgreementKeyProvider) throws {
        try requireOwnKey(folderKey)
        touchID = try HardwareWrappedKey.wrap(folderKey.bytes, keys: keys, authenticating: touchIDAssociatedData)
    }

    public mutating func disableTouchID() {
        touchID = nil
    }

    /// Öffnet den Touch-ID-Slot. Die Schlüsselvereinbarung läuft in der Secure Enclave und
    /// verlangt dort den Fingerabdruck.
    ///
    /// Fehler des Schlüssels selbst gehen unverändert an den Aufrufer: abgebrochener Dialog,
    /// oder ein Schlüssel, der nach geänderten Fingerabdrücken ungültig ist. In beiden Fällen
    /// bleibt das Passwort der Weg.
    public func unlockWithTouchID(keys: some KeyAgreementKeyProvider) throws -> FolderKey {
        guard let touchID else { throw VaultHeaderError.touchIDNotEnabled }
        do {
            let bytes = try touchID.unwrap(keys: keys, authenticating: touchIDAssociatedData)
            let folderKey = try FolderKey(bytes: bytes)
            try requireOwnKey(folderKey)
            return folderKey
        } catch CipherError.authenticationFailed {
            throw VaultHeaderError.touchIDSlotInvalid
        }
    }

    private var touchIDAssociatedData: Data {
        KeySlot.associatedData(formatVersion: formatVersion, slotID: Self.touchIDSlotID)
    }
}
