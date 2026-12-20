import CryptoKit
import Foundation
import LatchFoldCore
import LatchFoldCrypto
import LocalAuthentication
import Security
import Testing

/// Ob Touch ID eingerichtet und gerade nutzbar ist. Ohne das legt die Secure Enclave keinen
/// Schlüssel mit Bindung an die Fingerabdrücke an.
private var biometryIsUsable: Bool {
    LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
}

private let context = Data("latchfold.tests".utf8)

@Suite struct SecureEnclaveProtectionTests {
    @Test func coversBothKinds() {
        #expect(SecureEnclaveKeyProvider.Protection.allCases == [.deviceOnly, .currentBiometry])
        #expect(SecureEnclaveKeyProvider(protection: .deviceOnly).protection == .deviceOnly)
        #expect(SecureEnclaveKeyProvider(protection: .currentBiometry).protection == .currentBiometry)
    }

    @Test func availabilityFollowsTheSystem() {
        #expect(SecureEnclaveKeyProvider.isAvailable == SecureEnclave.isAvailable)
    }

    @Test func errorIsComparable() {
        #expect(SecureEnclaveError.accessControlUnavailable == .accessControlUnavailable)
    }
}

/// Schlüssel ohne Biometrie: alles läuft ohne Benutzerabfrage und damit automatisch.
@Suite(.enabled(if: SecureEnclaveKeyProvider.isAvailable))
struct DeviceOnlySecureEnclaveKeyTests {
    let keys = SecureEnclaveKeyProvider(protection: .deviceOnly)

    @Test func createsDistinctOpaqueKeys() throws {
        let first = try keys.createKey()
        let second = try keys.createKey()
        #expect(!first.isEmpty)
        #expect(first != second)
        #expect(try keys.loadKey(blob: first).publicKey.rawRepresentation
            != keys.loadKey(blob: second).publicKey.rawRepresentation)
    }

    @Test func loadedKeyIsTheCreatedOne() throws {
        let blob = try keys.createKey()
        let once = try keys.loadKey(blob: blob)
        let twice = try keys.loadKey(blob: blob)
        #expect(once.publicKey.rawRepresentation == twice.publicKey.rawRepresentation)
        #expect(once.dataRepresentation == blob)
    }

    /// Mit einem Text für den Dialog lädt derselbe Schlüssel. Ohne Biometrie fragt niemand.
    @Test func loadsWithALocalizedReason() throws {
        let blob = try keys.createKey()
        let withReason = SecureEnclaveKeyProvider(protection: .deviceOnly, localizedReason: "unlock a test folder")
        #expect(withReason.localizedReason == "unlock a test folder")
        #expect(keys.localizedReason == nil)
        let software = P256.KeyAgreement.PrivateKey()
        #expect(try withReason.loadKey(blob: blob).sharedSecretFromKeyAgreement(with: software.publicKey)
            == keys.loadKey(blob: blob).sharedSecretFromKeyAgreement(with: software.publicKey))
    }

    @Test func rejectsForeignBlob() {
        #expect(throws: (any Error).self) { try keys.loadKey(blob: Data(repeating: 1, count: 64)) }
        #expect(throws: (any Error).self) { try keys.loadKey(blob: Data()) }
    }

    /// Die Schlüsselvereinbarung in der Secure Enclave ergibt dasselbe wie die Gegenseite in Software.
    @Test func keyAgreementMatchesSoftwareCounterpart() throws {
        let enclaveKey = try keys.loadKey(blob: keys.createKey())
        let software = P256.KeyAgreement.PrivateKey()
        let fromEnclave = try enclaveKey.sharedSecretFromKeyAgreement(with: software.publicKey)
        let fromSoftware = try software.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        #expect(fromEnclave == fromSoftware)
    }

    @Test func wrapsAndUnwrapsASecret() throws {
        let secret = Data(repeating: 7, count: 32)
        let wrapped = try HardwareWrappedKey.wrap(secret, keys: keys, authenticating: context)
        #expect(try wrapped.unwrap(keys: keys, authenticating: context) == secret)
        #expect(throws: CipherError.authenticationFailed) {
            try wrapped.unwrap(keys: keys, authenticating: Data("other".utf8))
        }
    }

    /// Der Weg der App: Konfiguration verschlüsselt in einer Datei, ihr Schlüssel an die
    /// Secure Enclave gewickelt in einer zweiten.
    @Test func protectsTheConfigurationOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("latchfold-crypto-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let locations = StorageLocations(directory: directory)
        let store = ConfigurationStore(
            keys: HardwareConfigurationKeyStore(keys: keys, record: FileBlobStore(url: locations.configurationKey)),
            blobs: FileBlobStore(url: locations.configuration)
        )
        var generator = SystemRandomNumberGenerator()
        var configuration = AppConfiguration()
        try configuration.registry.register(RegisteredFolder(
            displayName: "Tax 2026", path: "/Users/test/Tax 2026",
            lockout: LockoutState(failuresInStage: 2, totalFailures: 2)
        ))

        try store.save(configuration, using: &generator)
        #expect(try store.load() == configuration)

        let onDisk = try Data(contentsOf: locations.configuration) + Data(contentsOf: locations.configurationKey)
        #expect(onDisk.range(of: Data("Tax 2026".utf8)) == nil)
    }
}

/// Schlüssel mit Bindung an Touch ID. Geprüft wird nur, was ohne Finger geht: Anlegen, Laden
/// und Wickeln. Das Auspacken verlangt den Fingerabdruck und steht als Eigentümertest in
/// `scripts/owner-test-touchid.sh`.
@Suite(.enabled(if: SecureEnclaveKeyProvider.isAvailable && biometryIsUsable))
struct BiometricSecureEnclaveKeyTests {
    let keys = SecureEnclaveKeyProvider(protection: .currentBiometry)

    @Test func createsAndLoadsWithoutPrompt() throws {
        let blob = try keys.createKey()
        #expect(!blob.isEmpty)
        #expect(try keys.loadKey(blob: blob).publicKey.x963Representation.count == 65)
    }

    @Test func wrapsWithoutPrompt() throws {
        let wrapped = try HardwareWrappedKey.wrap(Data(repeating: 7, count: 32), keys: keys, authenticating: context)
        #expect(!wrapped.keyBlob.isEmpty)
    }

    @Test func enablesTheTouchIDSlotOfAHeader() throws {
        var generator = SystemRandomNumberGenerator()
        let vault = try VaultHeader.create(
            password: "correct horse battery", parameters: .pbkdf2Default, kdf: PBKDF2KeyDerivation(),
            recoveryCodeCount: 0, using: &generator
        )
        var header = vault.header
        try header.enableTouchID(folderKey: vault.folderKey, keys: keys)
        #expect(try VaultHeader.decode(header.encoded()) == header)
        #expect(header.touchID != nil)
    }
}

/// Eigentümertest: das Auspacken mit einem an Touch ID gebundenen Schlüssel. Er wartet auf
/// einen Finger und läuft darum nur, wenn `scripts/owner-test-touchid.sh` ihn einschaltet.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LATCHFOLD_OWNER_TEST"] == "touchid"))
struct OwnerTouchIDTests {
    @Test func unlocksTheTouchIDSlotWithAFinger() throws {
        let keys = SecureEnclaveKeyProvider(protection: .currentBiometry)
        var generator = SystemRandomNumberGenerator()
        let vault = try VaultHeader.create(
            password: "correct horse battery", parameters: .pbkdf2Default, kdf: PBKDF2KeyDerivation(),
            recoveryCodeCount: 0, using: &generator
        )
        var header = vault.header
        try header.enableTouchID(folderKey: vault.folderKey, keys: keys)
        #expect(try header.unlockWithTouchID(keys: keys) == vault.folderKey)
    }
}
