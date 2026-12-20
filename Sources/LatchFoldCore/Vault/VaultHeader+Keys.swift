import Foundation

/// Ergebnis beim Anlegen eines neuen Headers.
///
/// Die Codes gibt es nur hier im Klartext. Der Aufrufer zeigt sie einmal an und verwirft sie.
public struct NewVault: Sendable {
    public let header: VaultHeader
    public let folderKey: FolderKey
    public let recoveryCodes: [RecoveryCode]
}

extension VaultHeader {
    /// Legt einen Header mit neuem Ordnerschlüssel, Passwort-Slot und Wiederherstellungscodes an.
    public static func create(
        password: String,
        parameters: KDFParameters,
        kdf: some KeyDerivation,
        recoveryCodeCount: Int = RecoveryCode.defaultSetSize,
        using generator: inout some RandomNumberGenerator
    ) throws -> NewVault {
        let folderKey = FolderKey.random(using: &generator)
        var header = VaultHeader(
            formatVersion: currentFormatVersion,
            kdf: parameters,
            keyCheck: folderKey.checkValue,
            slots: [],
            touchID: nil,
            volumeID: nil
        )
        try header.replacePassword(password, folderKey: folderKey, kdf: kdf, using: &generator)
        let codes = try header.regenerateRecoveryCodes(
            folderKey: folderKey, kdf: kdf, count: recoveryCodeCount, using: &generator
        )
        return NewVault(header: header, folderKey: folderKey, recoveryCodes: codes)
    }

    /// Öffnet den Passwort-Slot.
    public func unlock(password: String, kdf: some KeyDerivation) throws -> FolderKey {
        do {
            return try open(passwordSlot(), secret: password, kdf: kdf)
        } catch CipherError.authenticationFailed {
            throw VaultHeaderError.wrongPassword
        }
    }

    /// Öffnet den Slot, der zum Code passt, und entfernt ihn. Jeder Code gilt genau einmal.
    ///
    /// Der Aufrufer muss den veränderten Header sofort speichern, sonst bleibt der Code gültig.
    /// Weil jeder Slot einen eigenen Salt hat, braucht es im schlechtesten Fall eine
    /// Schlüsselableitung je verbleibendem Code.
    public mutating func unlock(recoveryCode userInput: String, kdf: some KeyDerivation) throws -> FolderKey {
        let code = try RecoveryCode(userInput: userInput)
        for slot in recoverySlots {
            do {
                let folderKey = try open(slot, secret: code.formatted, kdf: kdf)
                slots.removeAll { $0.id == slot.id }
                return folderKey
            } catch CipherError.authenticationFailed {
                continue
            }
        }
        throw VaultHeaderError.wrongRecoveryCode
    }

    /// Ersetzt den Passwort-Slot, zum Beispiel nach dem Entsperren mit einem Wiederherstellungscode.
    public mutating func replacePassword(
        _ newPassword: String,
        folderKey: FolderKey,
        kdf: some KeyDerivation,
        using generator: inout some RandomNumberGenerator
    ) throws {
        try PasswordPolicy.validate(newPassword)
        try requireOwnKey(folderKey)
        let slot = try seal(
            folderKey, id: Self.passwordSlotID, kind: .password, secret: newPassword, kdf: kdf, using: &generator
        )
        slots = [slot] + recoverySlots
    }

    /// Verwirft alle bisherigen Codes und stellt neue aus.
    public mutating func regenerateRecoveryCodes(
        folderKey: FolderKey,
        kdf: some KeyDerivation,
        count: Int = RecoveryCode.defaultSetSize,
        using generator: inout some RandomNumberGenerator
    ) throws -> [RecoveryCode] {
        try requireOwnKey(folderKey)
        let codes = RecoveryCode.generateSet(count: count, using: &generator)
        var fresh: [KeySlot] = []
        for code in codes {
            let id = "recovery-" + RandomBytes.make(count: 8, using: &generator).hexString
            fresh.append(try seal(
                folderKey, id: id, kind: .recovery, secret: code.formatted, kdf: kdf, using: &generator
            ))
        }
        slots = slots.filter { $0.kind == .password } + fresh
        return codes
    }

    private func seal(
        _ folderKey: FolderKey,
        id: String,
        kind: KeySlot.Kind,
        secret: String,
        kdf: some KeyDerivation,
        using generator: inout some RandomNumberGenerator
    ) throws -> KeySlot {
        try KeySlot.seal(
            folderKey, id: id, kind: kind, secret: secret,
            formatVersion: formatVersion, parameters: self.kdf, kdf: kdf, using: &generator
        )
    }

    /// Öffnet einen Slot und prüft, dass der Schlüssel zu diesem Header gehört. Ein aus einem
    /// anderen Ordner hineinkopierter Slot fällt damit auf.
    private func open(_ slot: KeySlot, secret: String, kdf: some KeyDerivation) throws -> FolderKey {
        let folderKey = try slot.open(
            secret: secret, formatVersion: formatVersion, parameters: self.kdf, kdf: kdf
        )
        try requireOwnKey(folderKey)
        return folderKey
    }

    /// Wirft `folderKeyMismatch`, wenn der Schlüssel nicht zu diesem Header gehört. Schützt vor
    /// dem Wickeln eines fremden Schlüssels und vor einem Image, zu dem der Header nicht passt.
    /// Beides würde den Ordner unbrauchbar machen.
    public func requireOwnKey(_ folderKey: FolderKey) throws {
        guard folderKey.matches(checkValue: keyCheck) else {
            throw VaultHeaderError.folderKeyMismatch
        }
    }
}
