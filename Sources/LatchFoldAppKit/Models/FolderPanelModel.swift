import Combine
import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Zustand des Panels, das vor jeder Aktion an einem geschützten Ordner steht: entsperren,
/// Passwort ändern, neue Wiederherstellungscodes, Schutz entfernen.
///
/// Immer zuerst Passwort, Wiederherstellungscode oder Touch ID. Erst der Beleg daraus führt
/// die Aktion aus.
@MainActor
public final class FolderPanelModel: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case authentication
        /// Nur beim Ändern des Passworts: das neue eingeben.
        case newPassword
        case working
        /// Nur bei neuen Codes: anzeigen, bis der Benutzer das Aufbewahren bestätigt.
        case recoveryCodes
        /// Nur beim Entsperren: das Volume im Image wurde von aussen gelöscht oder neu
        /// formatiert. Geöffnet wird erst, wenn der Benutzer das bestätigt.
        case replacedVolume
        case finished
        /// Die Schwelle zum Vernichten war erreicht.
        case destroyed
        case failed(FailureReason)
    }

    public enum Feedback: Equatable, Sendable {
        case none
        case wrongPassword(remainingAttempts: Int)
        case wrongRecoveryCode(remainingAttempts: Int)
        case invalidRecoveryCode
        case blocked(until: Date, failures: Int)
        case touchIDFailed
    }

    public let purpose: FolderPurpose
    public let folder: FolderSummary
    /// Der Ordner hat einen Touch-ID-Slot, und Touch ID ist nutzbar.
    public let offersTouchID: Bool

    @Published public var password = ""
    @Published public var recoveryCode = ""
    @Published public var usesRecoveryCode = false
    @Published public var newPassword = NewPasswordInput()
    @Published public var storedRecoveryCodes = false
    @Published public private(set) var phase = Phase.authentication
    @Published public private(set) var feedback: Feedback
    @Published public private(set) var isBusy = false
    /// Gesetzt, wenn ein Wiederherstellungscode verbraucht wurde.
    @Published public private(set) var recoveryCodesLeft: Int?
    @Published public private(set) var recoveryCodes: [String] = []
    @Published public private(set) var progress = 0.0
    /// Der entsperrte Ordner, den die App im Finder öffnet.
    @Published public private(set) var openedFolder: URL?

    private let service: FolderService
    private var grant: Grant?

    public init(purpose: FolderPurpose, folder: FolderSummary, offersTouchID: Bool, service: FolderService) {
        self.purpose = purpose
        self.folder = folder
        self.offersTouchID = offersTouchID
        self.service = service
        feedback = folder.blockedUntil.map { .blocked(until: $0, failures: folder.failedAttempts) } ?? .none
    }

    public var isBlocked: Bool {
        if case .blocked = feedback { true } else { false }
    }

    public var canSubmit: Bool {
        !isBusy && !isBlocked && !(usesRecoveryCode ? recoveryCode : password).isEmpty
    }

    public var canUseTouchID: Bool {
        offersTouchID && !isBusy && !isBlocked
    }

    /// Nach dem Entsperren mit Passwort oder Touch ID bleibt nichts zu zeigen. Nach einem
    /// Wiederherstellungscode steht noch, wie viele Codes übrig sind.
    public var closesWhenFinished: Bool {
        purpose == .open && recoveryCodesLeft == nil
    }

    public func submit() async {
        guard canSubmit else { return }
        await authenticate(with: usesRecoveryCode ? .recoveryCode(recoveryCode) : .password(password))
    }

    public func useTouchID() async {
        guard canUseTouchID else { return }
        await authenticate(with: .touchID)
    }

    public func saveNewPassword() async {
        guard let grant, newPassword.isValid, !isBusy else { return }
        await run {
            try await self.service.changePassword(
                grant, to: self.newPassword.password, confirmation: self.newPassword.confirmation
            )
            self.newPassword = NewPasswordInput()
            self.phase = .finished
        }
        self.grant = nil
    }

    /// Öffnet den Ordner, obwohl sein Volume ersetzt wurde. Der Benutzer hat die Warnung gelesen.
    public func openReplacedVolume() async {
        guard phase == .replacedVolume, let grant, !isBusy else { return }
        await run {
            self.openedFolder = try await self.service.open(grant, acceptingReplacedVolume: true)
            self.phase = .finished
        }
        self.grant = nil
    }

    /// Schliesst die Anzeige der neuen Codes, sobald das Aufbewahren bestätigt ist.
    public func confirmRecoveryCodes() {
        guard phase == .recoveryCodes, storedRecoveryCodes else { return }
        recoveryCodes = []
        phase = .finished
    }

    private func authenticate(with credential: Credential) async {
        await run {
            switch try await self.service.authenticate(folder: self.folder.id, with: credential) {
            case .granted(let grant, let recoveryCodesLeft):
                self.password = ""
                self.recoveryCode = ""
                self.feedback = .none
                self.recoveryCodesLeft = recoveryCodesLeft
                try await self.perform(with: grant)
            case .wrongSecret(let remainingAttempts):
                self.feedback = self.usesRecoveryCode
                    ? .wrongRecoveryCode(remainingAttempts: remainingAttempts)
                    : .wrongPassword(remainingAttempts: remainingAttempts)
            case .invalidRecoveryCode:
                self.feedback = .invalidRecoveryCode
            case .blocked(let until, let failures):
                self.feedback = .blocked(until: until, failures: failures)
            case .destroyed:
                self.phase = .destroyed
            case .touchIDFailed:
                self.feedback = .touchIDFailed
            }
        }
    }

    private func perform(with grant: Grant) async throws {
        switch purpose {
        case .open:
            do {
                openedFolder = try await service.open(grant)
                phase = .finished
            } catch VaultError.volumeReplaced {
                self.grant = grant
                phase = .replacedVolume
            }
        case .changePassword:
            self.grant = grant
            phase = .newPassword
        case .newRecoveryCodes:
            recoveryCodes = try await service.regenerateRecoveryCodes(grant)
            phase = .recoveryCodes
        case .removeProtection:
            phase = .working
            try await service.removeProtection(grant) { [weak self] completed in
                Task { @MainActor in self?.report(completed) }
            }
            phase = .finished
        }
    }

    /// Führt einen Schritt aus und zeigt währenddessen "beschäftigt". Jeder Fehler beendet das Panel.
    private func run(_ body: @MainActor () async throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await body()
        } catch {
            phase = .failed(FailureReason(error))
        }
    }

    private func report(_ completed: VaultStep) {
        progress = max(progress, ProgressFraction.of(completed, in: VaultStep.removeProtectionSequence))
    }
}
