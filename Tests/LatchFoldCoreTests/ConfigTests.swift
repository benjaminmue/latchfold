import CryptoKit
import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

private func folder(_ name: String, id: UUID = UUID()) -> RegisteredFolder {
    RegisteredFolder(id: id, displayName: name, path: "/Users/test/\(name)")
}

@Suite struct RegisteredFolderTests {
    @Test func defaults() {
        let folder = RegisteredFolder(displayName: "Tax", path: "/Users/test/Tax")
        #expect(folder.displayName == "Tax")
        #expect(folder.path == "/Users/test/Tax")
        #expect(folder.bookmark == nil)
        #expect(folder.state == .locked)
        #expect(!folder.touchIDEnabled)
        #expect(folder.lockout == LockoutState())
        #expect(folder.id != RegisteredFolder(displayName: "Tax", path: "/Users/test/Tax").id)
    }

    @Test func keepsExplicitValues() {
        let id = UUID()
        let folder = RegisteredFolder(
            id: id, displayName: "Tax", path: "/a", bookmark: Data([1, 2]), state: .blocked, touchIDEnabled: true,
            lockout: LockoutState(stageIndex: 1, failuresInStage: 2, totalFailures: 7, lockedUntil: Fixture.now)
        )
        #expect(folder.id == id)
        #expect(folder.lockout.totalFailures == 7)
        #expect(folder.lockout.lockedUntil == Fixture.now)
        #expect(folder.bookmark == Data([1, 2]))
        #expect(folder.state == .blocked)
        #expect(folder.touchIDEnabled)
    }

    @Test(arguments: [
        ("/Users/test/Tax/", "/Users/test/Tax"),
        ("/Users/test/./Tax", "/Users/test/Tax"),
        ("/Users/test/Other/../Tax", "/Users/test/Tax"),
        ("/Users//test/Tax", "/Users/test/Tax"),
        ("/Users/test/Tax 2026", "/Users/test/Tax 2026"),
    ])
    func pathIsStandardized(input: String, expected: String) {
        #expect(FolderPath.canonical(input) == expected)
        #expect(RegisteredFolder(displayName: "x", path: input).path == expected)
    }

    @Test func statesHaveStableRawValues() {
        #expect(FolderState.allCases.map(\.rawValue) == ["locked", "unlocked", "blocked", "offline"])
    }

    @Test func codableRoundTrip() throws {
        let original = RegisteredFolder(
            displayName: "Tax", path: "/a", bookmark: Data([9]), state: .offline, touchIDEnabled: true,
            lockout: LockoutState(stageIndex: 2, failuresInStage: 1, totalFailures: 11, lockedUntil: Fixture.now)
        )
        let decoded = try JSONDecoder().decode(RegisteredFolder.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }
}

@Suite struct FolderRegistryTests {
    @Test func startsEmpty() {
        #expect(FolderRegistry().folders.isEmpty)
    }

    @Test func registerAndLookUp() throws {
        var registry = FolderRegistry()
        let tax = folder("Tax")
        let photos = folder("Photos")
        try registry.register(tax)
        try registry.register(photos)

        #expect(registry.folders == [tax, photos])
        #expect(registry.folder(withID: photos.id) == photos)
        #expect(registry.folder(withID: UUID()) == nil)
        #expect(registry.folder(atPath: "/Users/test/Tax") == tax)
        #expect(registry.folder(atPath: "/Users/test/Other/../Tax/") == tax)
        #expect(registry.folder(atPath: "/Users/test/Missing") == nil)
    }

    @Test func rejectsDuplicateID() throws {
        var registry = FolderRegistry()
        let tax = folder("Tax")
        try registry.register(tax)
        #expect(throws: FolderRegistryError.duplicateID(tax.id)) {
            try registry.register(folder("Other", id: tax.id))
        }
        #expect(throws: FolderRegistryError.duplicateID(tax.id)) { try registry.register(tax) }
        #expect(registry.folders.count == 1)
    }

    @Test func rejectsDuplicatePathInAnySpelling() throws {
        var registry = FolderRegistry()
        try registry.register(folder("Tax"))
        #expect(throws: FolderRegistryError.duplicatePath("/Users/test/Tax")) {
            try registry.register(RegisteredFolder(displayName: "Again", path: "/Users/test/./Tax/"))
        }
        #expect(registry.folders.count == 1)
    }

    @Test func updateChangesOnlyTheNamedFolder() throws {
        var registry = FolderRegistry()
        let tax = folder("Tax")
        let photos = folder("Photos")
        try registry.register(tax)
        try registry.register(photos)

        try registry.update(tax.id) {
            $0.state = .unlocked
            $0.touchIDEnabled = true
            $0.displayName = "Tax 2026"
            $0.bookmark = Data([7])
        }
        let updated = try #require(registry.folder(withID: tax.id))
        #expect(updated.state == .unlocked)
        #expect(updated.touchIDEnabled)
        #expect(updated.displayName == "Tax 2026")
        #expect(updated.bookmark == Data([7]))
        #expect(registry.folder(withID: photos.id) == photos)
    }

    @Test func updateStandardizesAndGuardsThePath() throws {
        var registry = FolderRegistry()
        let tax = folder("Tax")
        let photos = folder("Photos")
        try registry.register(tax)
        try registry.register(photos)

        try registry.update(tax.id) { $0.path = "/Users/test/Moved/" }
        #expect(registry.folder(withID: tax.id)?.path == "/Users/test/Moved")

        try registry.update(tax.id) { $0.path = "/Users/test/Moved" }
        #expect(throws: FolderRegistryError.duplicatePath("/Users/test/Photos")) {
            try registry.update(tax.id) { $0.path = "/Users/test/Photos/" }
        }
        #expect(registry.folder(withID: tax.id)?.path == "/Users/test/Moved")
    }

    @Test func updateOfUnknownFolderFails() {
        var registry = FolderRegistry()
        let id = UUID()
        #expect(throws: FolderRegistryError.unknownFolder(id)) {
            try registry.update(id) { $0.state = .unlocked }
        }
    }

    @Test func removeReturnsTheFolder() throws {
        var registry = FolderRegistry()
        let tax = folder("Tax")
        let photos = folder("Photos")
        try registry.register(tax)
        try registry.register(photos)

        #expect(try registry.remove(tax.id) == tax)
        #expect(registry.folders == [photos])
        #expect(throws: FolderRegistryError.unknownFolder(tax.id)) { try registry.remove(tax.id) }
        try registry.register(tax)
        #expect(registry.folders.count == 2)
    }

    @Test func codableRoundTrip() throws {
        var registry = FolderRegistry()
        try registry.register(folder("Tax"))
        let decoded = try JSONDecoder().decode(FolderRegistry.self, from: JSONEncoder().encode(registry))
        #expect(decoded == registry)
    }
}

@Suite struct AppSettingsTests {
    private func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    @Test func defaults() {
        let settings = AppSettings()
        #expect(settings.idleLockEnabled)
        #expect(settings.idleLockMinutes == 5)
        #expect(settings.lockoutPolicy == .standard)
        #expect(settings.requireAppPassword)
        #expect(!settings.touchIDForSettings)
        #expect(settings.checkForUpdatesAutomatically)
        #expect(!settings.betaChannel)
        #expect(AppSettings.idleLockMinutesRange == 1...720)
    }

    /// Konfiguration aus einer älteren Version: fehlende Felder behalten die Vorgabe.
    @Test func missingFieldsFallBackToDefaults() throws {
        #expect(try decode("{}") == AppSettings())
        let partial = try decode("{\"idleLockMinutes\":15,\"betaChannel\":true}")
        #expect(partial.idleLockMinutes == 15)
        #expect(partial.betaChannel)
        #expect(partial.idleLockEnabled)
        #expect(partial.lockoutPolicy == .standard)
    }

    /// Die Einstellung zur Update-Suche steht unter ihrem ersten Namen in der Datei, damit
    /// eine Konfiguration von vor den Updates ihren Wert behält.
    @Test func updateCheckKeepsItsStoredName() throws {
        #expect(try !decode("{\"checkForUpdatesDaily\":false}").checkForUpdatesAutomatically)
        var settings = AppSettings()
        settings.checkForUpdatesAutomatically = false
        let stored = try #require(String(data: JSONEncoder().encode(settings), encoding: .utf8))
        #expect(stored.contains("\"checkForUpdatesDaily\":false"))
    }

    @Test func codableRoundTripKeepsEveryField() throws {
        var settings = AppSettings()
        settings.idleLockEnabled = false
        settings.idleLockMinutes = 42
        settings.lockoutPolicy = try LockoutPolicy.escalating.withDestroyThreshold(25)
        settings.requireAppPassword = false
        settings.touchIDForSettings = true
        settings.checkForUpdatesAutomatically = false
        settings.betaChannel = true
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func invalidStoredPolicyIsAnError() {
        #expect(throws: (any Error).self) { try decode("{\"lockoutPolicy\":{\"stages\":[]}}") }
        #expect(throws: (any Error).self) { try decode("{\"idleLockMinutes\":\"five\"}") }
    }

    @Test(arguments: [(-5, 1), (0, 1), (1, 1), (5, 5), (720, 720), (721, 720), (100_000, 720)])
    func sanitizedClampsMinutes(stored: Int, expected: Int) {
        var settings = AppSettings()
        settings.idleLockMinutes = stored
        settings.betaChannel = true
        let clean = settings.sanitized()
        #expect(clean.idleLockMinutes == expected)
        #expect(clean.betaChannel)
    }

    @Test(arguments: [(1, 60), (5, 300), (720, 43200), (0, 60), (9999, 43200)])
    func idleTimeoutInSeconds(minutes: Int, seconds: Int) {
        var settings = AppSettings()
        settings.idleLockMinutes = minutes
        #expect(settings.idleTimeout == .seconds(seconds))
    }

    @Test func idleTimeoutIsNilWhenDisabled() {
        var settings = AppSettings()
        settings.idleLockEnabled = false
        #expect(settings.idleTimeout == nil)
        #expect(settings.idleLockMinutes == 5)
    }
}

@Suite struct AppConfigurationTests {
    static func sample() throws -> AppConfiguration {
        var generator = SeededGenerator()
        var configuration = AppConfiguration()
        configuration.settings.idleLockMinutes = 10
        try configuration.registry.register(folder("Tax"))
        configuration.appPassword = try AppPasswordVerifier.create(
            password: Fixture.password, parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
        configuration.appPasswordLockout = LockoutState(failuresInStage: 2, totalFailures: 2)
        return configuration
    }

    @Test func defaults() {
        let configuration = AppConfiguration()
        #expect(configuration.settings == AppSettings())
        #expect(configuration.registry == FolderRegistry())
        #expect(configuration.appPassword == nil)
        #expect(configuration.appPasswordLockout == LockoutState())
    }

    @Test func emptyObjectDecodesToDefaults() throws {
        #expect(try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8)) == AppConfiguration())
    }

    @Test func codableRoundTrip() throws {
        let configuration = try Self.sample()
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(decoded == configuration)
        #expect(decoded.appPassword != nil)
        #expect(decoded.appPasswordLockout.totalFailures == 2)
    }
}

@Suite struct ConfigurationCipherTests {
    let key = SymmetricKey(data: Data(repeating: 4, count: 32))

    @Test func roundTrip() throws {
        let configuration = try AppConfigurationTests.sample()
        let blob = try ConfigurationCipher.seal(configuration, key: key)
        #expect(try ConfigurationCipher.open(blob, key: key) == configuration)
    }

    @Test func blobShowsNoPlaintext() throws {
        let blob = try ConfigurationCipher.seal(AppConfigurationTests.sample(), key: key)
        for needle in ["Tax", "/Users/test", "settings", "appPassword", "argon2id"] {
            #expect(blob.range(of: Data(needle.utf8)) == nil)
        }
    }

    @Test func wrongKeyIsUnreadable() throws {
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: key)
        #expect(throws: ConfigurationError.unreadable) {
            try ConfigurationCipher.open(blob, key: SymmetricKey(data: Data(repeating: 5, count: 32)))
        }
    }

    @Test(arguments: [0, 15, -1])
    func tamperedBlobIsUnreadable(offset: Int) throws {
        var blob = try ConfigurationCipher.seal(AppConfiguration(), key: key)
        let index = offset >= 0 ? offset : blob.count + offset
        blob[index] ^= 0x01
        #expect(throws: ConfigurationError.unreadable) { try ConfigurationCipher.open(blob, key: key) }
    }

    @Test func emptyAndTruncatedBlobsAreUnreadable() throws {
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: key)
        #expect(throws: ConfigurationError.unreadable) { try ConfigurationCipher.open(Data(), key: key) }
        #expect(throws: ConfigurationError.unreadable) { try ConfigurationCipher.open(blob.dropLast(), key: key) }
    }

    /// Richtig verschlüsselt, aber kein Konfigurations-JSON.
    @Test func validCiphertextWithForeignContentIsUnreadable() throws {
        let blob = try AuthenticatedCipher.seal(
            Data("[1,2,3]".utf8), key: key, authenticating: Data("latchfold.config.v1".utf8)
        )
        #expect(throws: ConfigurationError.unreadable) { try ConfigurationCipher.open(blob, key: key) }
    }

    /// Ein für einen anderen Zweck verschlüsselter Blob wird nicht als Konfiguration angenommen.
    @Test func blobSealedForAnotherPurposeIsUnreadable() throws {
        let plaintext = try JSONEncoder().encode(AppConfiguration())
        let blob = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: Data("other".utf8))
        #expect(throws: ConfigurationError.unreadable) { try ConfigurationCipher.open(blob, key: key) }
    }

    @Test(arguments: [0, 16, 31, 33])
    func keyMustBe256Bit(byteCount: Int) throws {
        let badKey = SymmetricKey(data: Data(repeating: 4, count: byteCount))
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: key)
        #expect(throws: ConfigurationError.invalidKey) { try ConfigurationCipher.seal(AppConfiguration(), key: badKey) }
        #expect(throws: ConfigurationError.invalidKey) { try ConfigurationCipher.open(blob, key: badKey) }
    }
}

@Suite struct ConfigurationStoreTests {
    @Test func firstLoadReturnsDefaultsWithoutWriting() throws {
        let keys = InMemoryStore()
        let blobs = InMemoryStore()
        let store = ConfigurationStore(keys: keys, blobs: blobs)
        #expect(try store.load() == AppConfiguration())
        #expect(keys.writeCount == 0)
        #expect(blobs.writeCount == 0)
    }

    @Test func saveThenLoad() throws {
        let keys = InMemoryStore()
        let blobs = InMemoryStore()
        let store = ConfigurationStore(keys: keys, blobs: blobs)
        var generator = SeededGenerator()
        let configuration = try AppConfigurationTests.sample()

        try store.save(configuration, using: &generator)
        #expect(try store.load() == configuration)
        #expect(keys.current?.count == 32)
        #expect(blobs.current?.range(of: Data("Tax".utf8)) == nil)
    }

    @Test func keyIsCreatedOnceAndReused() throws {
        let keys = InMemoryStore()
        let blobs = InMemoryStore()
        let store = ConfigurationStore(keys: keys, blobs: blobs)
        var generator = SeededGenerator()

        try store.save(AppConfiguration(), using: &generator)
        let firstKey = keys.current
        let second = try AppConfigurationTests.sample()
        try store.save(second, using: &generator)

        #expect(keys.writeCount == 1)
        #expect(keys.current == firstKey)
        #expect(blobs.writeCount == 2)
        #expect(try store.load() == second)
    }

    @Test func existingKeyIsUsed() throws {
        let key = Data(repeating: 6, count: 32)
        let keys = InMemoryStore(key)
        let blobs = InMemoryStore()
        var generator = SeededGenerator()
        try ConfigurationStore(keys: keys, blobs: blobs).save(AppConfiguration(), using: &generator)

        #expect(keys.writeCount == 0)
        let blob = try #require(blobs.current)
        #expect(try ConfigurationCipher.open(blob, key: SymmetricKey(data: key)) == AppConfiguration())
    }

    @Test func blobWithoutKeyIsReported() throws {
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: SymmetricKey(size: .bits256))
        let store = ConfigurationStore(keys: InMemoryStore(), blobs: InMemoryStore(blob))
        #expect(throws: ConfigurationError.keyMissing) { try store.load() }
    }

    @Test(arguments: [0, 16, 31, 33])
    func storedKeyOfWrongLengthIsReported(byteCount: Int) throws {
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: SymmetricKey(size: .bits256))
        let store = ConfigurationStore(
            keys: InMemoryStore(Data(repeating: 1, count: byteCount)), blobs: InMemoryStore(blob)
        )
        var generator = SeededGenerator()
        #expect(throws: ConfigurationError.invalidKey) { try store.load() }
        #expect(throws: ConfigurationError.invalidKey) { try store.save(AppConfiguration(), using: &generator) }
    }

    @Test func foreignKeyMakesTheBlobUnreadable() throws {
        let blob = try ConfigurationCipher.seal(AppConfiguration(), key: SymmetricKey(size: .bits256))
        let store = ConfigurationStore(
            keys: InMemoryStore(Data(repeating: 1, count: 32)), blobs: InMemoryStore(blob)
        )
        #expect(throws: ConfigurationError.unreadable) { try store.load() }
    }

    @Test func storageFailuresAreNotSwallowed() {
        var generator = SeededGenerator()
        let noKeyStore = ConfigurationStore(keys: InMemoryStore(failsOnWrite: true), blobs: InMemoryStore())
        #expect(throws: StoreFailure.unavailable) { try noKeyStore.save(AppConfiguration(), using: &generator) }

        let keys = InMemoryStore()
        let noBlobStore = ConfigurationStore(keys: keys, blobs: InMemoryStore(failsOnWrite: true))
        #expect(throws: StoreFailure.unavailable) { try noBlobStore.save(AppConfiguration(), using: &generator) }
        #expect(keys.writeCount == 1)
    }

    @Test func keyLengthIs32Bytes() {
        #expect(ConfigurationStore<InMemoryStore, InMemoryStore>.keyLength == 32)
    }
}
