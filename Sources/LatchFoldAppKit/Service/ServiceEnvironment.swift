import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldCrypto
import LatchFoldEngine

/// Alles, was der Ordnerdienst von aussen braucht. Tests setzen hier Attrappen ein.
public struct ServiceEnvironment: Sendable {
    public var vault: any VaultOperating
    public var store: any ConfigurationPersisting
    public var kdf: any KeyDerivation
    public var kdfParameters: KDFParameters
    /// Schlüssel für den Touch-ID-Slot eines Ordners mit diesem Namen. `nil`, wenn der Mac
    /// keine Secure Enclave hat oder Touch ID gerade nicht nutzbar ist.
    public var touchIDKeys: @Sendable (_ folderName: String) -> (any KeyAgreementKeyProvider)?
    public var now: @Sendable () -> Date
    public var scanOpenFiles: @Sendable (URL) -> OpenFilesReport
    public var syncDetector: SyncLocationDetector
    public var home: URL
    /// Ob die Finder-Erweiterung läuft und Sichtbarkeit meldet. Ohne sie zählt für die Frist
    /// der Nichtbenutzung nur, ob Dateien offen sind.
    public var finderEventsAvailable: @Sendable () -> Bool
    /// Meldet der Erweiterung die entsperrten Ordner.
    public var publish: @Sendable (FolderStateBroadcast) -> Void
    /// Sagt Finder, dass sich an diesen Pfaden etwas geändert hat. Ohne das zeigt er Icon und
    /// Badge eines Ordners erst nach erneutem Öffnen des Fensters richtig.
    public var refreshFinder: @Sendable (_ paths: [String]) -> Void

    public init(
        vault: any VaultOperating,
        store: any ConfigurationPersisting,
        kdf: any KeyDerivation,
        kdfParameters: KDFParameters,
        touchIDKeys: @escaping @Sendable (String) -> (any KeyAgreementKeyProvider)?,
        now: @escaping @Sendable () -> Date,
        scanOpenFiles: @escaping @Sendable (URL) -> OpenFilesReport,
        syncDetector: SyncLocationDetector,
        home: URL,
        finderEventsAvailable: @escaping @Sendable () -> Bool,
        publish: @escaping @Sendable (FolderStateBroadcast) -> Void,
        refreshFinder: @escaping @Sendable ([String]) -> Void
    ) {
        self.vault = vault
        self.store = store
        self.kdf = kdf
        self.kdfParameters = kdfParameters
        self.touchIDKeys = touchIDKeys
        self.now = now
        self.scanOpenFiles = scanOpenFiles
        self.syncDetector = syncDetector
        self.home = home
        self.finderEventsAvailable = finderEventsAvailable
        self.publish = publish
        self.refreshFinder = refreshFinder
    }

    /// Die produktive Umgebung: Argon2id, echte Disk-Images, Konfiguration verschlüsselt unter
    /// einem Schlüssel der Secure Enclave.
    public static func live(
        locations: StorageLocations,
        touchIDKeys: @escaping @Sendable (String) -> (any KeyAgreementKeyProvider)?,
        finderEventsAvailable: @escaping @Sendable () -> Bool,
        publish: @escaping @Sendable (FolderStateBroadcast) -> Void,
        refreshFinder: @escaping @Sendable ([String]) -> Void
    ) -> ServiceEnvironment {
        let keyStore = HardwareConfigurationKeyStore(
            keys: SecureEnclaveKeyProvider(protection: .deviceOnly),
            record: FileBlobStore(url: locations.configurationKey)
        )
        let journalKeys = HardwareConfigurationKeyStore(
            keys: SecureEnclaveKeyProvider(protection: .deviceOnly),
            record: FileBlobStore(url: locations.journalKey),
            purpose: .journal
        )
        return ServiceEnvironment(
            vault: VaultEngine(
                images: DiskImageTools.preferred(), journalDirectory: locations.journal, journalKeys: journalKeys
            ),
            store: ConfigurationStore(keys: keyStore, blobs: FileBlobStore(url: locations.configuration)),
            kdf: Argon2idKeyDerivation(),
            kdfParameters: .argon2idDefault,
            touchIDKeys: touchIDKeys,
            now: { Date() },
            scanOpenFiles: OpenFileScanner.scan(below:),
            syncDetector: SyncLocationDetector(),
            home: FileManager.default.homeDirectoryForCurrentUser,
            finderEventsAvailable: finderEventsAvailable,
            publish: publish,
            refreshFinder: refreshFinder
        )
    }
}
