import CryptoKit
import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

/// Schlüssel, dessen Vereinbarung scheitert, wie bei einem abgebrochenen Touch-ID-Dialog.
private struct RefusingKey: KeyAgreementPrivateKey {
    enum Failure: Error, Equatable { case cancelled }

    let publicKey = P256.KeyAgreement.PrivateKey().publicKey

    func sharedSecretFromKeyAgreement(with publicKeyShare: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
        throw Failure.cancelled
    }
}

private struct RefusingKeyProvider: KeyAgreementKeyProvider {
    func createKey() throws -> Data { Data([1]) }
    func loadKey(blob: Data) throws -> RefusingKey { RefusingKey() }
}

private struct UnavailableKeyProvider: KeyAgreementKeyProvider {
    func createKey() throws -> Data { throw StoreFailure.unavailable }
    func loadKey(blob: Data) throws -> P256.KeyAgreement.PrivateKey { throw StoreFailure.unavailable }
}

@Suite struct HardwareWrappedKeyTests {
    let keys = SoftwareKeyProvider()
    let secret = Data(repeating: 7, count: 32)
    let context = Data("test.context".utf8)

    private func changed(
        _ wrapped: HardwareWrappedKey,
        keyBlob: Data? = nil,
        ephemeralPublicKey: Data? = nil,
        sealedSecret: Data? = nil
    ) -> HardwareWrappedKey {
        HardwareWrappedKey(
            keyBlob: keyBlob ?? wrapped.keyBlob,
            ephemeralPublicKey: ephemeralPublicKey ?? wrapped.ephemeralPublicKey,
            sealedSecret: sealedSecret ?? wrapped.sealedSecret
        )
    }

    @Test func wrapThenUnwrap() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(try wrapped.unwrap(keys: keys, authenticating: context) == secret)
    }

    @Test func layout() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(HardwareWrappedKey.publicKeyLength == 65)
        #expect(wrapped.ephemeralPublicKey.count == 65)
        #expect(wrapped.sealedSecret.count == secret.count + AuthenticatedCipher.overhead)
        #expect(wrapped.sealedSecret.range(of: secret) == nil)
        #expect(try keys.loadKey(blob: wrapped.keyBlob).rawRepresentation == wrapped.keyBlob)
    }

    /// Jedes Wickeln erzeugt einen neuen Empfängerschlüssel und einen neuen flüchtigen Schlüssel.
    @Test func everyWrapIsFresh() throws {
        let first = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let second = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(first.keyBlob != second.keyBlob)
        #expect(first.ephemeralPublicKey != second.ephemeralPublicKey)
        #expect(first.sealedSecret != second.sealedSecret)
    }

    @Test func sealForExistingKeyKeepsTheBlob() throws {
        let recipient = P256.KeyAgreement.PrivateKey()
        let blob = Data("opaque".utf8)
        let wrapped = try HardwareWrappedKey.seal(
            secret, keyBlob: blob, recipient: recipient.publicKey, authenticating: context
        )
        #expect(wrapped.keyBlob == blob)
        #expect(try wrapped.open(with: recipient, authenticating: context) == secret)
    }

    @Test func otherAssociatedDataFails() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(throws: CipherError.authenticationFailed) {
            try wrapped.unwrap(keys: keys, authenticating: Data("other.context".utf8))
        }
    }

    @Test func otherRecipientFails() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let stranger = changed(wrapped, keyBlob: try keys.createKey())
        #expect(throws: CipherError.authenticationFailed) { try stranger.unwrap(keys: keys, authenticating: context) }
    }

    @Test func changedCiphertextFails() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        var sealed = wrapped.sealedSecret
        sealed[sealed.count / 2] ^= 0x01
        #expect(throws: CipherError.authenticationFailed) {
            try changed(wrapped, sealedSecret: sealed).unwrap(keys: keys, authenticating: context)
        }
    }

    @Test func otherEphemeralKeyFails() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let other = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        #expect(throws: CipherError.authenticationFailed) {
            try changed(wrapped, ephemeralPublicKey: other).unwrap(keys: keys, authenticating: context)
        }
    }

    @Test(arguments: [0, 64, 66])
    func malformedEphemeralKeyFails(length: Int) throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let broken = changed(wrapped, ephemeralPublicKey: Data(repeating: 4, count: length))
        #expect(throws: CipherError.authenticationFailed) { try broken.unwrap(keys: keys, authenticating: context) }
    }

    /// Ein Punkt mit richtiger Länge, der nicht auf der Kurve liegt.
    @Test func ephemeralKeyOffTheCurveFails() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let offCurve = Data([0x04]) + Data(repeating: 1, count: 64)
        #expect(throws: CipherError.authenticationFailed) {
            try changed(wrapped, ephemeralPublicKey: offCurve).unwrap(keys: keys, authenticating: context)
        }
    }

    @Test func providerFailuresAreNotSwallowed() throws {
        #expect(throws: StoreFailure.unavailable) {
            try HardwareWrappedKey.wrap(secret, keys: UnavailableKeyProvider(), authenticating: context)
        }
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(throws: StoreFailure.unavailable) {
            try wrapped.unwrap(keys: UnavailableKeyProvider(), authenticating: context)
        }
    }

    @Test func keyAgreementFailureReachesTheCaller() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(throws: RefusingKey.Failure.cancelled) {
            try wrapped.unwrap(keys: RefusingKeyProvider(), authenticating: context)
        }
    }

    @Test func codableRoundTripWithStableNames() throws {
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        let encoded = try JSONEncoder().encode(wrapped)
        #expect(try JSONDecoder().decode(HardwareWrappedKey.self, from: encoded) == wrapped)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(object.keys) == ["keyBlob", "ephemeralPublicKey", "sealedSecret"])
    }
}

@Suite struct TouchIDSlotTests {
    let keys = SoftwareKeyProvider()

    private func enabled(seed: UInt64 = 1) throws -> (header: VaultHeader, folderKey: FolderKey) {
        let vault = try Fixture.vault(seed: seed, recoveryCodeCount: 1)
        var header = vault.header
        try header.enableTouchID(folderKey: vault.folderKey, keys: keys)
        return (header, vault.folderKey)
    }

    @Test func slotIdentifierIsStable() {
        #expect(VaultHeader.touchIDSlotID == "touchid")
    }

    @Test func enableThenUnlock() throws {
        let (header, folderKey) = try enabled()
        try header.validate()
        #expect(try header.unlockWithTouchID(keys: keys) == folderKey)
    }

    @Test func enableAgainReplacesTheKey() throws {
        var (header, folderKey) = try enabled()
        let first = try #require(header.touchID)
        try header.enableTouchID(folderKey: folderKey, keys: keys)
        #expect(header.touchID?.keyBlob != first.keyBlob)
        #expect(try header.unlockWithTouchID(keys: keys) == folderKey)
    }

    @Test func enableRejectsForeignFolderKey() throws {
        var header = try Fixture.vault().header
        let foreign = try Fixture.vault(seed: 2).folderKey
        #expect(throws: VaultHeaderError.folderKeyMismatch) { try header.enableTouchID(folderKey: foreign, keys: keys) }
        #expect(header.touchID == nil)
    }

    @Test func unlockWithoutSlotIsReported() throws {
        let header = try Fixture.vault().header
        #expect(throws: VaultHeaderError.touchIDNotEnabled) { try header.unlockWithTouchID(keys: keys) }
    }

    @Test func disableRemovesTheSlot() throws {
        var (header, _) = try enabled()
        header.disableTouchID()
        #expect(header.touchID == nil)
        #expect(throws: VaultHeaderError.touchIDNotEnabled) { try header.unlockWithTouchID(keys: keys) }
    }

    @Test func passwordAndRecoveryChangesKeepTheSlot() throws {
        var (header, folderKey) = try enabled()
        var generator = SeededGenerator(seed: 9)
        try header.replacePassword("another long password", folderKey: folderKey, kdf: Fixture.kdf, using: &generator)
        _ = try header.regenerateRecoveryCodes(folderKey: folderKey, kdf: Fixture.kdf, count: 1, using: &generator)
        #expect(try header.unlockWithTouchID(keys: keys) == folderKey)
    }

    /// Der Slot eines anderen Ordners packt dessen Schlüssel aus, der hier nicht passt.
    @Test func slotOfAnotherFolderIsRejected() throws {
        var (header, _) = try enabled()
        header.touchID = try enabled(seed: 2).header.touchID
        #expect(throws: VaultHeaderError.folderKeyMismatch) { try header.unlockWithTouchID(keys: keys) }
    }

    @Test func slotForAnotherKeyIsInvalid() throws {
        var (header, _) = try enabled()
        let slot = try #require(header.touchID)
        header.touchID = HardwareWrappedKey(
            keyBlob: try keys.createKey(), ephemeralPublicKey: slot.ephemeralPublicKey, sealedSecret: slot.sealedSecret
        )
        #expect(throws: VaultHeaderError.touchIDSlotInvalid) { try header.unlockWithTouchID(keys: keys) }
    }

    @Test func keyFailureReachesTheCaller() throws {
        let (header, _) = try enabled()
        #expect(throws: StoreFailure.unavailable) { try header.unlockWithTouchID(keys: UnavailableKeyProvider()) }
    }

    @Test(arguments: [(0, 65, 60), (8, 64, 60), (8, 66, 60), (8, 65, 59), (8, 65, 61)])
    func validateChecksSlotLayout(blob: Int, ephemeral: Int, sealed: Int) throws {
        var header = try Fixture.vault().header
        header.touchID = HardwareWrappedKey(
            keyBlob: Data(repeating: 1, count: blob),
            ephemeralPublicKey: Data(repeating: 2, count: ephemeral),
            sealedSecret: Data(repeating: 3, count: sealed)
        )
        #expect(throws: VaultHeaderError.malformedSlot(id: "touchid")) { try header.validate() }
    }
}

@Suite struct HardwareConfigurationKeyStoreTests {
    let keys = SoftwareKeyProvider()
    let key = Data(repeating: 5, count: 32)

    @Test func noRecordMeansNoKey() throws {
        let missing = try HardwareConfigurationKeyStore(keys: keys, record: InMemoryStore()).loadKey()
        #expect(missing == nil)
    }

    @Test func storeThenLoad() throws {
        let record = InMemoryStore()
        let store = HardwareConfigurationKeyStore(keys: keys, record: record)
        try store.storeKey(key)
        #expect(try store.loadKey() == key)
        #expect(record.current?.range(of: key) == nil)
    }

    @Test func storingAgainUsesANewHardwareKey() throws {
        let record = InMemoryStore()
        let store = HardwareConfigurationKeyStore(keys: keys, record: record)
        try store.storeKey(key)
        let first = record.current
        try store.storeKey(key)
        #expect(record.current != first)
        #expect(record.writeCount == 2)
        #expect(try store.loadKey() == key)
    }

    @Test(arguments: ["", "not json", "{}"])
    func unreadableRecordIsReported(text: String) {
        let store = HardwareConfigurationKeyStore(keys: keys, record: InMemoryStore(Data(text.utf8)))
        #expect(throws: ConfigurationError.unreadable) { try store.loadKey() }
    }

    /// Ein Eintrag, der für einen anderen Zweck gewickelt wurde, öffnet sich hier nicht.
    @Test func recordWrappedForAnotherPurposeFails() throws {
        let foreign = try HardwareWrappedKey.wrap(key, keys: keys, authenticating: Data("other".utf8))
        let store = HardwareConfigurationKeyStore(keys: keys, record: InMemoryStore(try JSONEncoder().encode(foreign)))
        #expect(throws: CipherError.authenticationFailed) { try store.loadKey() }
    }

    /// Jeder Zweck hat seinen eigenen Schlüssel: ein Eintrag für die Konfiguration öffnet sich
    /// nicht als Schlüssel der Journale und umgekehrt. Ohne Angabe gilt die Konfiguration.
    @Test func purposesDoNotOpenEachOther() throws {
        typealias Store = HardwareConfigurationKeyStore<SoftwareKeyProvider, InMemoryStore>
        #expect(Store.Purpose.allCases.map(\.rawValue) == ["latchfold.config-key.v1", "latchfold.journal-key.v1"])
        for purpose in Store.Purpose.allCases {
            let record = InMemoryStore()
            try HardwareConfigurationKeyStore(keys: keys, record: record, purpose: purpose).storeKey(key)
            for reader in Store.Purpose.allCases {
                let store = HardwareConfigurationKeyStore(keys: keys, record: record, purpose: reader)
                if reader == purpose {
                    #expect(try store.loadKey() == key)
                } else {
                    #expect(throws: CipherError.authenticationFailed) { try store.loadKey() }
                }
            }
            if purpose == .configuration {
                #expect(try HardwareConfigurationKeyStore(keys: keys, record: record).loadKey() == key)
            }
        }
    }

    @Test func failuresAreNotSwallowed() {
        let unwritable = HardwareConfigurationKeyStore(keys: keys, record: InMemoryStore(failsOnWrite: true))
        #expect(throws: StoreFailure.unavailable) { try unwritable.storeKey(key) }
        let noHardware = HardwareConfigurationKeyStore(keys: UnavailableKeyProvider(), record: InMemoryStore())
        #expect(throws: StoreFailure.unavailable) { try noHardware.storeKey(key) }
    }

    @Test func worksBehindTheConfigurationStore() throws {
        let record = InMemoryStore()
        let blobs = InMemoryStore()
        let store = ConfigurationStore(keys: HardwareConfigurationKeyStore(keys: keys, record: record), blobs: blobs)
        var generator = SeededGenerator()
        var configuration = AppConfiguration()
        try configuration.registry.register(RegisteredFolder(
            displayName: "Tax", path: "/a", lockout: LockoutState(failuresInStage: 3, totalFailures: 3)
        ))

        try store.save(configuration, using: &generator)
        try store.save(configuration, using: &generator)
        #expect(record.writeCount == 1)
        #expect(try store.load() == configuration)
        #expect(try store.load().registry.folders.first?.lockout.totalFailures == 3)
    }
}
