import Combine
import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Zustand des Sperr-Assistenten: Hinweis, Passwort, Bestätigung, Wiederherstellungscodes,
/// dann das Sperren selbst. Für einen Ordner im Bereich eines Cloud-Dienstes beginnt er gleich
/// mit der Ablehnung und fragt nach nichts.
@MainActor
public final class LockWizardModel: ObservableObject {
    public enum Step: Equatable, Sendable {
        /// Ankündigung der Abfrage von macOS für Dokumente und Schreibtisch. Nur bei Bedarf.
        case notice
        case password
        case acknowledgement
        case recoveryCodes
        case working
        case done
        case failed(FailureReason)
    }

    public let folder: URL
    public let advice: LockAdvice

    @Published public var input = NewPasswordInput()
    @Published public var savedInPasswordManager = false
    @Published public var allowTouchID = true
    @Published public var storedRecoveryCodes = false
    @Published public private(set) var step: Step
    @Published public private(set) var recoveryCodes: [String] = []
    /// Fortschritt des Sperrens von 0 bis 1.
    @Published public private(set) var progress = 0.0
    @Published public private(set) var isBusy = false

    private let service: FolderService
    private var pending: PendingVault?

    public init(folder: URL, advice: LockAdvice, service: FolderService) {
        self.folder = folder
        self.advice = advice
        self.service = service
        if let syncService = advice.syncService {
            step = .failed(.syncedLocation(syncService))
        } else {
            step = advice.hasNotice ? .notice : .password
        }
    }

    public var folderName: String {
        folder.lastPathComponent
    }

    /// Schritt für die Fortschrittsleiste, 1 bis 3. `nil` ausserhalb der drei Schritte.
    public var numberedStep: Int? {
        switch step {
        case .password: 1
        case .acknowledgement: 2
        case .recoveryCodes: 3
        case .notice, .working, .done, .failed: nil
        }
    }

    public var canContinue: Bool {
        guard !isBusy else { return false }
        switch step {
        case .notice: return true
        case .password: return input.isValid
        case .acknowledgement: return savedInPasswordManager
        case .recoveryCodes: return storedRecoveryCodes
        case .working, .done, .failed: return false
        }
    }

    public var canGoBack: Bool {
        !isBusy && (step == .acknowledgement || (step == .password && advice.hasNotice))
    }

    /// Der Knopf "Weiter", im letzten Schritt "Ordner sperren".
    public func advance() async {
        guard canContinue else { return }
        switch step {
        case .notice: step = .password
        case .password: step = .acknowledgement
        case .acknowledgement: await prepareVault()
        default: await lockFolder()
        }
    }

    public func goBack() {
        guard canGoBack else { return }
        step = step == .acknowledgement ? .password : .notice
    }

    /// Erzeugt Schlüssel und Codes. Das Passwort bleibt danach nicht im Modell stehen.
    private func prepareVault() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let vault = try await service.makeVault(
                password: input.password, confirmation: input.confirmation,
                folderName: folderName, allowTouchID: allowTouchID && advice.touchIDAvailable
            )
            input = NewPasswordInput()
            pending = vault
            recoveryCodes = vault.recoveryCodes
            step = .recoveryCodes
        } catch {
            step = .failed(FailureReason(error))
        }
    }

    private func lockFolder() async {
        guard let pending else { return }
        step = .working
        progress = 0
        do {
            try await service.lock(folder: folder, vault: pending) { [weak self] completed in
                Task { @MainActor in self?.report(completed) }
            }
            progress = 1
            step = .done
        } catch {
            step = .failed(FailureReason(error))
        }
        self.pending = nil
        recoveryCodes = []
    }

    private func report(_ completed: VaultStep) {
        progress = max(progress, ProgressFraction.of(completed, in: VaultStep.lockSequence))
    }
}

enum ProgressFraction {
    /// Anteil der erledigten Schritte, wenn `step` gerade abgeschlossen wurde.
    static func of(_ step: VaultStep, in sequence: [VaultStep]) -> Double {
        guard let index = sequence.firstIndex(of: step) else { return 0 }
        return Double(index + 1) / Double(sequence.count)
    }
}
