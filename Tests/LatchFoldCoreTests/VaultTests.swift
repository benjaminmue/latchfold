import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

@Suite struct FolderKeyTests {
    @Test func randomKeyHas32Bytes() {
        var generator = SeededGenerator()
        let key = FolderKey.random(using: &generator)
        #expect(FolderKey.byteCount == 32)
        #expect(key.bytes.count == 32)
    }

    @Test func randomKeysDiffer() {
        var generator = SeededGenerator()
        #expect(FolderKey.random(using: &generator) != FolderKey.random(using: &generator))
    }

    @Test func sameSeedGivesSameKey() {
        var first = SeededGenerator(seed: 5)
        var second = SeededGenerator(seed: 5)
        #expect(FolderKey.random(using: &first) == FolderKey.random(using: &second))
    }

    @Test(arguments: [0, 31, 33])
    func rejectsWrongLength(count: Int) {
        #expect(throws: FolderKeyError.invalidLength(count)) {
            try FolderKey(bytes: Data(repeating: 1, count: count))
        }
    }

    @Test func acceptsExactLength() throws {
        let bytes = Data(repeating: 1, count: 32)
        #expect(try FolderKey(bytes: bytes).bytes == bytes)
    }

    @Test func hexPassphraseIs64LowercaseHexCharacters() throws {
        let key = try FolderKey(bytes: Data((0 ..< 32).map { UInt8($0) }))
        #expect(key.hexPassphrase == "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    }

    @Test func checkValueMatchesOnlyItsOwnKey() throws {
        let key = try FolderKey(bytes: Data(repeating: 1, count: 32))
        let other = try FolderKey(bytes: Data(repeating: 2, count: 32))
        #expect(key.checkValue.count == 32)
        #expect(key.checkValue != key.bytes)
        #expect(key.matches(checkValue: key.checkValue))
        #expect(!key.matches(checkValue: other.checkValue))
        #expect(!key.matches(checkValue: Data()))
        #expect(!key.matches(checkValue: key.checkValue.dropLast()))
    }
}

@Suite struct KeySlotTests {
    let folderKey: FolderKey
    let slot: KeySlot

    init() throws {
        var generator = SeededGenerator()
        folderKey = FolderKey.random(using: &generator)
        slot = try KeySlot.seal(
            folderKey, id: "password", kind: .password, secret: "secret", formatVersion: 1,
            parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
    }

    private func open(
        _ slot: KeySlot, secret: String = "secret", formatVersion: Int = 1,
        parameters: KDFParameters = Fixture.parameters
    ) throws -> FolderKey {
        try slot.open(secret: secret, formatVersion: formatVersion, parameters: parameters, kdf: Fixture.kdf)
    }

    @Test func sealStoresIdentityAndLengths() {
        #expect(slot.id == "password")
        #expect(slot.kind == .password)
        #expect(slot.salt.count == 16)
        #expect(KeySlot.wrappedKeyLength == 60)
        #expect(slot.wrappedKey.count == 60)
        #expect(slot.wrappedKey.range(of: folderKey.bytes) == nil)
    }

    @Test func everySlotGetsItsOwnSalt() throws {
        var generator = SeededGenerator(seed: 9)
        let first = try KeySlot.seal(
            folderKey, id: "a", kind: .recovery, secret: "s", formatVersion: 1,
            parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
        let second = try KeySlot.seal(
            folderKey, id: "b", kind: .recovery, secret: "s", formatVersion: 1,
            parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
        #expect(first.kind == .recovery)
        #expect(first.salt != second.salt)
    }

    @Test func openReturnsTheFolderKey() throws {
        #expect(try open(slot) == folderKey)
    }

    @Test func wrongSecretFails() {
        #expect(throws: CipherError.authenticationFailed) { try open(slot, secret: "Secret") }
    }

    @Test func otherFormatVersionFails() {
        #expect(throws: CipherError.authenticationFailed) { try open(slot, formatVersion: 2) }
    }

    @Test func otherKDFParametersFail() {
        let other = KDFParameters(algorithm: .argon2id, memoryKiB: 262_144, iterations: 4, parallelism: 1)
        #expect(throws: CipherError.authenticationFailed) { try open(slot, parameters: other) }
    }

    /// Ein Slot lässt sich nicht unter anderer Kennung einsetzen.
    @Test func renamedSlotFails() {
        let renamed = KeySlot(id: "recovery-1", kind: slot.kind, salt: slot.salt, wrappedKey: slot.wrappedKey)
        #expect(throws: CipherError.authenticationFailed) { try open(renamed) }
    }

    @Test func otherSaltFails() {
        let resalted = KeySlot(
            id: slot.id, kind: slot.kind, salt: Data(repeating: 0, count: 16), wrappedKey: slot.wrappedKey
        )
        #expect(throws: CipherError.authenticationFailed) { try open(resalted) }
    }

    @Test func invalidParametersSurfaceAsKDFError() {
        let weak = KDFParameters(algorithm: .argon2id, memoryKiB: 1, iterations: 3, parallelism: 1)
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) { try open(slot, parameters: weak) }
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) {
            var generator = SeededGenerator()
            _ = try KeySlot.seal(
                folderKey, id: "x", kind: .password, secret: "s", formatVersion: 1,
                parameters: weak, kdf: Fixture.kdf, using: &generator
            )
        }
    }

    @Test func associatedDataBindsVersionAndSlot() {
        #expect(KeySlot.associatedData(formatVersion: 1, slotID: "password")
            == Data("latchfold.vault.v1|password".utf8))
        #expect(KeySlot.associatedData(formatVersion: 2, slotID: "recovery-ab")
            == Data("latchfold.vault.v2|recovery-ab".utf8))
    }

    @Test func kindRawValuesAreStable() {
        #expect(KeySlot.Kind.password.rawValue == "password")
        #expect(KeySlot.Kind.recovery.rawValue == "recovery")
    }
}

@Suite struct VaultHeaderCreationTests {
    @Test func createsPasswordSlotAndEightRecoverySlots() throws {
        let vault = try Fixture.vault()
        #expect(vault.header.formatVersion == 1)
        #expect(VaultHeader.currentFormatVersion == 1)
        #expect(vault.header.kdf == Fixture.parameters)
        #expect(vault.header.slots.count == 9)
        #expect(try vault.header.passwordSlot().id == "password")
        #expect(vault.header.recoverySlots.count == 8)
        #expect(vault.header.remainingRecoveryCodes == 8)
        #expect(vault.recoveryCodes.count == 8)
        #expect(vault.header.touchID == nil)
        #expect(vault.folderKey.matches(checkValue: vault.header.keyCheck))
        try vault.header.validate()
    }

    @Test func slotIdentifiersAreUnique() throws {
        let ids = try Fixture.vault().header.slots.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.dropFirst().allSatisfy { $0.hasPrefix("recovery-") && $0.count == "recovery-".count + 16 })
    }

    @Test(arguments: [0, 1, 3])
    func honoursRecoveryCodeCount(count: Int) throws {
        let vault = try Fixture.vault(recoveryCodeCount: count)
        #expect(vault.recoveryCodes.count == count)
        #expect(vault.header.remainingRecoveryCodes == count)
        try vault.header.validate()
    }

    @Test func differentSeedsGiveDifferentFolderKeys() throws {
        #expect(try Fixture.vault(seed: 1).folderKey != Fixture.vault(seed: 2).folderKey)
    }

    @Test func passwordLengthBoundary() throws {
        var generator = SeededGenerator()
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try VaultHeader.create(
                password: "elevenchars", parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
            )
        }
        let vault = try VaultHeader.create(
            password: "twelve chars", parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
        #expect(try vault.header.unlock(password: "twelve chars", kdf: Fixture.kdf) == vault.folderKey)
        #expect(vault.recoveryCodes.count == RecoveryCode.defaultSetSize)
    }

    @Test func rejectsInvalidKDFParameters() {
        var generator = SeededGenerator()
        let weak = KDFParameters(algorithm: .argon2id, memoryKiB: 262_144, iterations: 1, parallelism: 1)
        #expect(throws: KDFError.iterationsOutOfRange(allowed: 2...64)) {
            try VaultHeader.create(password: Fixture.password, parameters: weak, kdf: Fixture.kdf, using: &generator)
        }
    }

    @Test func headerFileContainsNoSecrets() throws {
        let vault = try Fixture.vault()
        let text = String(decoding: try vault.header.encoded(), as: UTF8.self)
        #expect(!text.contains(Fixture.password))
        #expect(!text.contains(vault.folderKey.hexPassphrase))
        #expect(!text.contains(vault.folderKey.bytes.base64EncodedString()))
        for code in vault.recoveryCodes {
            #expect(!text.contains(code.formatted))
        }
    }
}

@Suite struct VaultHeaderUnlockTests {
    @Test func correctPasswordReturnsFolderKey() throws {
        let vault = try Fixture.vault()
        #expect(try vault.header.unlock(password: Fixture.password, kdf: Fixture.kdf) == vault.folderKey)
    }

    @Test(arguments: ["", "correct horse batter", "correct horse battery ", "Correct horse battery"])
    func wrongPasswordFails(password: String) throws {
        let vault = try Fixture.vault()
        #expect(throws: VaultHeaderError.wrongPassword) {
            try vault.header.unlock(password: password, kdf: Fixture.kdf)
        }
    }

    @Test func tamperedPasswordSlotFails() throws {
        var header = try Fixture.vault().header
        let slot = try header.passwordSlot()
        var wrapped = slot.wrappedKey
        wrapped[20] ^= 0x80
        header.slots[0] = KeySlot(id: slot.id, kind: slot.kind, salt: slot.salt, wrappedKey: wrapped)
        #expect(throws: VaultHeaderError.wrongPassword) {
            try header.unlock(password: Fixture.password, kdf: Fixture.kdf)
        }
    }

    @Test func missingPasswordSlotFails() throws {
        var header = try Fixture.vault().header
        header.slots.removeFirst()
        #expect(throws: VaultHeaderError.missingPasswordSlot) {
            try header.unlock(password: Fixture.password, kdf: Fixture.kdf)
        }
    }

    @Test func wrongKDFImplementationSurfacesAsKDFError() throws {
        let vault = try Fixture.vault()
        #expect(throws: KDFError.algorithmMismatch(expected: .argon2id, actual: .pbkdf2HmacSHA256)) {
            try vault.header.unlock(password: Fixture.password, kdf: PBKDF2KeyDerivation())
        }
    }

    /// Ein Passwort-Slot aus einem anderen Ordner öffnet sich mit dessen Passwort,
    /// gehört aber nicht zu diesem Header.
    @Test func foreignPasswordSlotIsRejected() throws {
        var header = try Fixture.vault(seed: 1).header
        let foreign = try Fixture.vault(seed: 2).header
        header.slots[0] = try foreign.passwordSlot()
        #expect(throws: VaultHeaderError.folderKeyMismatch) {
            try header.unlock(password: Fixture.password, kdf: Fixture.kdf)
        }
    }

    @Test func everyRecoveryCodeWorksExactlyOnce() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        for (used, code) in vault.recoveryCodes.enumerated() {
            #expect(try header.unlock(recoveryCode: code.formatted, kdf: Fixture.kdf) == vault.folderKey)
            #expect(header.remainingRecoveryCodes == 8 - used - 1)
            #expect(throws: VaultHeaderError.wrongRecoveryCode) {
                try header.unlock(recoveryCode: code.formatted, kdf: Fixture.kdf)
            }
        }
        #expect(header.slots.count == 1)
        try header.validate()
    }

    @Test func usingACodeRemovesOnlyItsSlot() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        let removedID = header.recoverySlots[3].id
        _ = try header.unlock(recoveryCode: vault.recoveryCodes[3].formatted, kdf: Fixture.kdf)
        #expect(!header.slots.contains { $0.id == removedID })
        #expect(header.slots.count == 8)
        #expect(try header.unlock(password: Fixture.password, kdf: Fixture.kdf) == vault.folderKey)
    }

    @Test func recoveryCodeInputIsNormalized() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        let sloppy = " " + vault.recoveryCodes[0].formatted.lowercased().replacingOccurrences(of: "-", with: " ")
        #expect(try header.unlock(recoveryCode: sloppy, kdf: Fixture.kdf) == vault.folderKey)
    }

    @Test func wrongRecoveryCodeLeavesHeaderUntouched() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        #expect(throws: VaultHeaderError.wrongRecoveryCode) {
            try header.unlock(recoveryCode: "2222-3333-4444", kdf: Fixture.kdf)
        }
        #expect(header == vault.header)
    }

    @Test func malformedRecoveryCodeIsReportedAsSuch() throws {
        var header = try Fixture.vault().header
        #expect(throws: RecoveryCodeError.invalidLength(4)) {
            try header.unlock(recoveryCode: "ABCD", kdf: Fixture.kdf)
        }
        #expect(throws: RecoveryCodeError.invalidCharacter("0")) {
            try header.unlock(recoveryCode: "0BCD-EFGH-JKMN", kdf: Fixture.kdf)
        }
    }

    @Test func headerWithoutRecoverySlotsRejectsEveryCode() throws {
        let vault = try Fixture.vault(recoveryCodeCount: 0)
        var header = vault.header
        #expect(throws: VaultHeaderError.wrongRecoveryCode) {
            try header.unlock(recoveryCode: "2222-3333-4444", kdf: Fixture.kdf)
        }
    }

    @Test func foreignRecoverySlotIsRejected() throws {
        var header = try Fixture.vault(seed: 1, recoveryCodeCount: 0).header
        let foreign = try Fixture.vault(seed: 2, recoveryCodeCount: 1)
        header.slots.append(foreign.header.recoverySlots[0])
        #expect(throws: VaultHeaderError.folderKeyMismatch) {
            try header.unlock(recoveryCode: foreign.recoveryCodes[0].formatted, kdf: Fixture.kdf)
        }
        #expect(header.remainingRecoveryCodes == 1)
    }

    @Test func recoveryUnlockSurfacesKDFErrors() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        #expect(throws: KDFError.algorithmMismatch(expected: .argon2id, actual: .pbkdf2HmacSHA256)) {
            try header.unlock(recoveryCode: vault.recoveryCodes[0].formatted, kdf: PBKDF2KeyDerivation())
        }
    }
}

@Suite struct VaultHeaderRekeyTests {
    @Test func replacePasswordSwapsOnlyThePasswordSlot() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        var generator = SeededGenerator(seed: 77)
        try header.replacePassword("a brand new password", folderKey: vault.folderKey, kdf: Fixture.kdf, using: &generator)

        #expect(throws: VaultHeaderError.wrongPassword) {
            try header.unlock(password: Fixture.password, kdf: Fixture.kdf)
        }
        #expect(try header.unlock(password: "a brand new password", kdf: Fixture.kdf) == vault.folderKey)
        #expect(header.recoverySlots == vault.header.recoverySlots)
        #expect(header.slots.count == 9)
        try header.validate()
    }

    @Test func replacePasswordEnforcesPolicy() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        var generator = SeededGenerator()
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try header.replacePassword("short", folderKey: vault.folderKey, kdf: Fixture.kdf, using: &generator)
        }
        #expect(header == vault.header)
    }

    @Test func replacePasswordRejectsForeignKey() throws {
        let vault = try Fixture.vault(seed: 1)
        var header = vault.header
        var generator = SeededGenerator()
        let foreignKey = try Fixture.vault(seed: 2).folderKey
        #expect(throws: VaultHeaderError.folderKeyMismatch) {
            try header.replacePassword("a brand new password", folderKey: foreignKey, kdf: Fixture.kdf, using: &generator)
        }
        #expect(header == vault.header)
    }

    @Test func regenerateInvalidatesOldCodes() throws {
        let vault = try Fixture.vault()
        var header = vault.header
        var generator = SeededGenerator(seed: 78)
        let fresh = try header.regenerateRecoveryCodes(folderKey: vault.folderKey, kdf: Fixture.kdf, using: &generator)

        #expect(fresh.count == 8)
        #expect(Set(fresh).isDisjoint(with: vault.recoveryCodes))
        #expect(header.remainingRecoveryCodes == 8)
        #expect(try header.passwordSlot() == vault.header.passwordSlot())
        #expect(throws: VaultHeaderError.wrongRecoveryCode) {
            try header.unlock(recoveryCode: vault.recoveryCodes[0].formatted, kdf: Fixture.kdf)
        }
        #expect(try header.unlock(recoveryCode: fresh[7].formatted, kdf: Fixture.kdf) == vault.folderKey)
        try header.validate()
    }

    @Test(arguments: [0, 2])
    func regenerateHonoursCount(count: Int) throws {
        let vault = try Fixture.vault()
        var header = vault.header
        var generator = SeededGenerator()
        let fresh = try header.regenerateRecoveryCodes(
            folderKey: vault.folderKey, kdf: Fixture.kdf, count: count, using: &generator
        )
        #expect(fresh.count == count)
        #expect(header.remainingRecoveryCodes == count)
    }

    @Test func regenerateRejectsForeignKey() throws {
        let vault = try Fixture.vault(seed: 1)
        var header = vault.header
        var generator = SeededGenerator()
        let foreignKey = try Fixture.vault(seed: 2).folderKey
        #expect(throws: VaultHeaderError.folderKeyMismatch) {
            try header.regenerateRecoveryCodes(folderKey: foreignKey, kdf: Fixture.kdf, using: &generator)
        }
        #expect(header == vault.header)
    }
}

@Suite struct VaultHeaderFormatTests {
    private func slot(_ id: String, _ kind: KeySlot.Kind, salt: Int = 16, wrapped: Int = 60) -> KeySlot {
        KeySlot(id: id, kind: kind, salt: Data(repeating: 1, count: salt), wrappedKey: Data(repeating: 2, count: wrapped))
    }

    private func header(
        version: Int = 1,
        kdf: KDFParameters = Fixture.parameters,
        keyCheck: Int = 32,
        slots: [KeySlot]
    ) -> VaultHeader {
        VaultHeader(
            formatVersion: version, kdf: kdf, keyCheck: Data(repeating: 3, count: keyCheck), slots: slots, touchID: nil
        )
    }

    @Test func encodeDecodeRoundTrip() throws {
        let vault = try Fixture.vault()
        var original = vault.header
        #expect(try VaultHeader.decode(original.encoded()) == original)

        try original.enableTouchID(folderKey: vault.folderKey, keys: SoftwareKeyProvider())
        let decoded = try VaultHeader.decode(original.encoded())
        #expect(decoded == original)
        #expect(decoded.touchID != nil)
    }

    @Test func encodingIsStable() throws {
        let header = try Fixture.vault().header
        #expect(try header.encoded() == header.encoded())
        #expect(String(decoding: try header.encoded(), as: UTF8.self).contains("\"formatVersion\" : 1"))
    }

    @Test(arguments: ["", "not json", "[]", "{}", "{\"formatVersion\":\"1\"}"])
    func unreadableInputIsMalformed(text: String) {
        #expect(throws: VaultHeaderError.malformed) { try VaultHeader.decode(Data(text.utf8)) }
    }

    /// Eine fremde Version meldet sich als solche, auch wenn der Rest ganz anders aussieht.
    @Test(arguments: [0, 2, 99])
    func otherVersionIsUnsupported(version: Int) {
        #expect(throws: VaultHeaderError.unsupportedVersion(version)) {
            try VaultHeader.decode(Data("{\"formatVersion\":\(version),\"layout\":\"new\"}".utf8))
        }
    }

    @Test(arguments: ["kdf", "keyCheck", "slots"])
    func missingFieldIsMalformed(field: String) throws {
        var json = try Fixture.json(of: Fixture.vault().header)
        json[field] = nil
        #expect(throws: VaultHeaderError.malformed) { try VaultHeader.decode(Fixture.data(from: json)) }
    }

    @Test func unknownKDFAlgorithmIsMalformed() throws {
        var json = try Fixture.json(of: Fixture.vault().header)
        json["kdf"] = ["algorithm": "scrypt", "memoryKiB": 262_144, "iterations": 3, "parallelism": 1]
        #expect(throws: VaultHeaderError.malformed) { try VaultHeader.decode(Fixture.data(from: json)) }
    }

    @Test func decodeRunsValidation() throws {
        var json = try Fixture.json(of: Fixture.vault().header)
        json["kdf"] = ["algorithm": "argon2id", "memoryKiB": 8, "iterations": 3, "parallelism": 1]
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) {
            try VaultHeader.decode(Fixture.data(from: json))
        }

        json = try Fixture.json(of: Fixture.vault().header)
        let slots = try #require(json["slots"] as? [[String: Any]])
        json["slots"] = Array(slots.dropFirst())
        #expect(throws: VaultHeaderError.missingPasswordSlot) { try VaultHeader.decode(Fixture.data(from: json)) }
    }

    @Test func validateAcceptsMinimalHeader() throws {
        try header(slots: [slot("password", .password)]).validate()
    }

    @Test(arguments: [0, 2])
    func validateRejectsOtherVersion(version: Int) {
        #expect(throws: VaultHeaderError.unsupportedVersion(version)) {
            try header(version: version, slots: [slot("password", .password)]).validate()
        }
    }

    @Test func validateRejectsWeakKDF() {
        let weak = KDFParameters(algorithm: .argon2id, memoryKiB: 262_144, iterations: 3, parallelism: 0)
        #expect(throws: KDFError.parallelismOutOfRange(allowed: 1...16)) {
            try header(kdf: weak, slots: [slot("password", .password)]).validate()
        }
    }

    @Test(arguments: [0, 31, 33])
    func validateRejectsKeyCheckOfWrongLength(length: Int) {
        #expect(throws: VaultHeaderError.malformed) {
            try header(keyCheck: length, slots: [slot("password", .password)]).validate()
        }
    }

    @Test func validateRequiresExactlyOnePasswordSlot() {
        #expect(throws: VaultHeaderError.missingPasswordSlot) { try header(slots: []).validate() }
        #expect(throws: VaultHeaderError.missingPasswordSlot) {
            try header(slots: [slot("recovery-1", .recovery)]).validate()
        }
        #expect(throws: VaultHeaderError.multiplePasswordSlots) {
            try header(slots: [slot("password", .password), slot("password-2", .password)]).validate()
        }
    }

    @Test func validateRejectsDuplicateSlotIDs() {
        #expect(throws: VaultHeaderError.duplicateSlotID("recovery-1")) {
            try header(slots: [
                slot("password", .password), slot("recovery-1", .recovery), slot("recovery-1", .recovery),
            ]).validate()
        }
    }

    /// Ein Header von anderswo darf nicht beliebig viele Slots mitbringen: jeder kostet beim
    /// Prüfen eines Wiederherstellungscodes eine ganze Schlüsselableitung.
    @Test func validateLimitsTheNumberOfRecoverySlots() throws {
        let recovery = { (count: Int) in (0 ..< count).map { self.slot("recovery-\($0)", .recovery) } }
        try header(slots: [slot("password", .password)] + recovery(VaultHeader.maximumRecoverySlots)).validate()
        #expect(throws: VaultHeaderError.malformed) {
            try header(slots: [slot("password", .password)] + recovery(VaultHeader.maximumRecoverySlots + 1)).validate()
        }
        #expect(VaultHeader.maximumRecoverySlots >= RecoveryCode.defaultSetSize)
    }

    @Test(arguments: [0, 15, 17, 32])
    func validateChecksSaltLength(length: Int) throws {
        #expect(throws: VaultHeaderError.malformedSlot(id: "recovery-1")) {
            try header(slots: [slot("password", .password), slot("recovery-1", .recovery, salt: length)]).validate()
        }
        try header(slots: [slot("password", .password), slot("recovery-1", .recovery)]).validate()
    }

    @Test(arguments: [0, 59, 61])
    func validateChecksWrappedKeyLength(length: Int) {
        #expect(throws: VaultHeaderError.malformedSlot(id: "password")) {
            try header(slots: [slot("password", .password, wrapped: length)]).validate()
        }
    }

    @Test func passwordSlotLookup() throws {
        let password = slot("password", .password)
        #expect(try header(slots: [slot("recovery-1", .recovery), password]).passwordSlot() == password)
        #expect(header(slots: [slot("recovery-1", .recovery), password]).recoverySlots.map(\.id) == ["recovery-1"])
        #expect(header(slots: [password]).remainingRecoveryCodes == 0)
    }
}
