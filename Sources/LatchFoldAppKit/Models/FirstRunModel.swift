import Combine
import Foundation

/// Zustand der Einrichtung beim ersten Start: App-Passwort setzen, Finder-Erweiterung
/// einschalten. Das Login-Item wird dabei ohne Zutun eingetragen.
@MainActor
public final class FirstRunModel: ObservableObject {
    public enum Step: Equatable, Sendable {
        case password
        case finderExtension
        case finished
    }

    public enum LoginItemState: Equatable, Sendable {
        case pending
        case registered
        case failed
    }

    @Published public var input = NewPasswordInput()
    @Published public private(set) var step = Step.password
    @Published public private(set) var isBusy = false
    @Published public private(set) var failure: FailureReason?
    @Published public private(set) var isExtensionEnabled = false
    @Published public private(set) var loginItem = LoginItemState.pending

    private let service: FolderService
    private let system: any SystemIntegrating

    public init(service: FolderService, system: any SystemIntegrating) {
        self.service = service
        self.system = system
    }

    public var canSavePassword: Bool {
        input.isValid && !isBusy
    }

    public func savePassword() async {
        guard canSavePassword else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.setInitialAppPassword(input.password, confirmation: input.confirmation)
            input = NewPasswordInput()
            failure = nil
            registerLoginItem()
            refreshExtensionState()
            step = .finderExtension
        } catch {
            failure = FailureReason(error)
        }
    }

    /// Die Oberfläche fragt wiederholt, solange der Schritt offen ist: eingeschaltet wird die
    /// Erweiterung in den Systemeinstellungen, nicht hier.
    public func refreshExtensionState() {
        isExtensionEnabled = system.isFinderExtensionEnabled
    }

    public func openExtensionSettings() {
        system.showFinderExtensionSettings()
    }

    /// Auch ohne eingeschaltete Erweiterung lässt sich die Einrichtung abschliessen.
    public func finish() {
        guard step == .finderExtension else { return }
        step = .finished
    }

    private func registerLoginItem() {
        loginItem = (try? system.registerLoginItem()) == nil ? .failed : .registered
    }
}
