import Combine
import Foundation
import LatchFoldCore

/// Eine Stufe der Regel für Fehlversuche, wie die Einstellungen sie bearbeiten.
public struct LockoutStageDraft: Equatable, Sendable {
    public var attempts: Int
    public var minutes: Int

    public init(attempts: Int, minutes: Int) {
        self.attempts = attempts
        self.minutes = minutes
    }

    init(_ stage: LockoutStage) {
        attempts = stage.attempts
        minutes = max(Int(stage.lockout.components.seconds / 60), 1)
    }

    /// Die Stufe mit Werten im gültigen Bereich: mindestens ein Versuch, mindestens eine Minute.
    var stage: LockoutStage {
        LockoutStage(attempts: max(attempts, 1), lockout: .seconds(max(minutes, 1) * 60))
    }
}

/// Zustand des Einstellungsfensters: die Sperre davor, die Liste der Ordner und die Regeln.
@MainActor
public final class SettingsModel: ObservableObject {
    public enum Gate: Equatable, Sendable {
        case locked
        case unlocked
    }

    /// Die Bereiche hinter der Sperre, in der Reihenfolge der Seitenleiste.
    public enum Section: String, CaseIterable, Sendable {
        case folders, wrongPassword, autoLock, security, updates
    }

    public enum GateFeedback: Equatable, Sendable {
        case none
        case wrongPassword(remainingAttempts: Int)
        case blocked(until: Date)
        case touchIDFailed
    }

    /// Änderung, die erst nach erneuter Anmeldung gilt.
    public enum Reauthorization: Equatable, Sendable {
        case enableDestroy(threshold: Int)
    }

    public static let defaultDestroyThreshold = 20

    @Published public var gatePassword = ""
    /// Der gezeigte Bereich. Jedes Öffnen des Fensters beginnt bei den Ordnern.
    @Published public var section = Section.folders
    @Published public private(set) var gate = Gate.locked
    @Published public private(set) var gateFeedback = GateFeedback.none
    @Published public private(set) var isBusy = false
    @Published public private(set) var settings = AppSettings()
    @Published public private(set) var folders: [FolderSummary] = []
    /// Auswahl unter "Falsches Passwort". "Eigene" bleibt gewählt, auch wenn die Stufen
    /// gerade einer Vorgabe gleichen.
    @Published public private(set) var preset = LockoutPolicy.Preset.standard
    @Published public private(set) var pendingReauthorization: Reauthorization?
    @Published public private(set) var failure: FailureReason?

    private let service: FolderService
    private let biometry: any BiometricAuthenticating

    public init(service: FolderService, biometry: any BiometricAuthenticating) {
        self.service = service
        self.biometry = biometry
    }

    /// Ob dieser Mac Touch ID gerade anbietet.
    public var isBiometryAvailable: Bool {
        biometry.isAvailable
    }

    public var offersTouchID: Bool {
        settings.touchIDForSettings && biometry.isAvailable
    }

    public var stages: [LockoutStageDraft] {
        settings.lockoutPolicy.stages.map(LockoutStageDraft.init)
    }

    public var destroyThreshold: Int? {
        settings.lockoutPolicy.destroyAfterTotalFailures
    }

    /// Beim Öffnen des Fensters. Ohne verlangtes App-Passwort ist es sofort offen.
    public func load() async {
        settings = await service.settings()
        preset = settings.lockoutPolicy.preset
        gateFeedback = .none
        if settings.requireAppPassword {
            gate = .locked
        } else {
            await open()
        }
    }

    /// Beim Schliessen des Fensters: das nächste Öffnen fragt wieder.
    public func lock() {
        gate = .locked
        gatePassword = ""
        section = .folders
        folders = []
        pendingReauthorization = nil
    }

    public func unlock() async {
        guard !gatePassword.isEmpty, !isBusy else { return }
        if await verify(gatePassword) {
            await open()
        }
        gatePassword = ""
    }

    public func unlockWithTouchID(reason: String) async {
        guard offersTouchID, !isBusy else { return }
        if await biometry.authenticate(reason: reason) {
            await open()
        } else {
            gateFeedback = .touchIDFailed
        }
    }

    public func refreshFolders() async {
        guard gate == .unlocked else { return }
        folders = await service.folders()
    }

    /// Streicht einen nicht erreichbaren Ordner aus der Liste.
    public func forget(_ id: UUID) async {
        guard gate == .unlocked else { return }
        do {
            try await service.forget(folder: id)
        } catch {
            failure = FailureReason(error)
        }
        await refreshFolders()
    }

    // MARK: - Falsches Passwort

    public func select(_ preset: LockoutPolicy.Preset) async {
        self.preset = preset
        switch preset {
        case .standard: await setStages(LockoutPolicy.standard.stages)
        case .escalating: await setStages(LockoutPolicy.escalating.stages)
        case .custom: break
        }
    }

    public func setStage(at index: Int, to draft: LockoutStageDraft) async {
        var stages = settings.lockoutPolicy.stages
        guard stages.indices.contains(index) else { return }
        stages[index] = draft.stage
        await setStages(stages, as: .custom)
    }

    /// Hängt eine Stufe an, die der letzten gleicht.
    public func addStage() async {
        let stages = settings.lockoutPolicy.stages
        await setStages(stages + stages.suffix(1), as: .custom)
    }

    /// Entfernt eine Stufe. Die letzte bleibt, ohne Stufe gibt es keine Regel.
    public func removeStage(at index: Int) async {
        var stages = settings.lockoutPolicy.stages
        guard stages.count > 1, stages.indices.contains(index) else { return }
        stages.remove(at: index)
        await setStages(stages, as: .custom)
    }

    /// Schaltet "Ordner vernichten nach N Fehlversuchen". Ausschalten und das Ändern der Zahl
    /// gelten sofort. Einschalten ist nicht umkehrbar in seinen Folgen und verlangt deshalb
    /// zuerst die erneute Anmeldung.
    public func setDestroy(enabled: Bool, threshold: Int) async {
        let threshold = max(threshold, 1)
        if enabled, destroyThreshold == nil {
            pendingReauthorization = .enableDestroy(threshold: threshold)
        } else {
            await applyDestroyThreshold(enabled ? threshold : nil)
        }
    }

    public func confirmReauthorization(password: String) async {
        guard pendingReauthorization != nil, !isBusy else { return }
        if await verify(password) {
            await applyPendingReauthorization()
        }
    }

    public func confirmReauthorizationWithTouchID(reason: String) async {
        guard pendingReauthorization != nil, offersTouchID, !isBusy else { return }
        if await biometry.authenticate(reason: reason) {
            await applyPendingReauthorization()
        } else {
            gateFeedback = .touchIDFailed
        }
    }

    public func cancelReauthorization() {
        pendingReauthorization = nil
        gateFeedback = .none
    }

    // MARK: - Automatische Sperre, Sicherheit, Updates

    public func setIdleLock(enabled: Bool) async {
        await apply { $0.idleLockEnabled = enabled }
    }

    public func setIdleLock(minutes: Int) async {
        await apply { $0.idleLockMinutes = minutes }
    }

    public func setRequireAppPassword(_ required: Bool) async {
        await apply { $0.requireAppPassword = required }
    }

    public func setTouchIDForSettings(_ enabled: Bool) async {
        await apply { $0.touchIDForSettings = enabled }
    }

    public func setCheckForUpdatesDaily(_ enabled: Bool) async {
        await apply { $0.checkForUpdatesDaily = enabled }
    }

    /// Ersetzt das App-Passwort. `true`, wenn das bisherige gestimmt hat und das neue gilt.
    public func changeAppPassword(current: String, new: NewPasswordInput) async -> Bool {
        guard gate == .unlocked, new.isValid, !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await service.changeAppPassword(
                current: current, new: new.password, confirmation: new.confirmation
            )
            gateFeedback = Self.feedback(for: result)
            return result == .granted
        } catch {
            failure = FailureReason(error)
            return false
        }
    }

    // MARK: - Intern

    private func open() async {
        gate = .unlocked
        gateFeedback = .none
        await refreshFolders()
    }

    /// Prüft das App-Passwort und hält das Ergebnis für die Anzeige fest.
    private func verify(_ password: String) async -> Bool {
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await service.verifyAppPassword(password)
            gateFeedback = Self.feedback(for: result)
            return result == .granted
        } catch {
            failure = FailureReason(error)
            return false
        }
    }

    private static func feedback(for result: AppAuthenticationResult) -> GateFeedback {
        switch result {
        case .granted: .none
        case .wrongPassword(let remainingAttempts): .wrongPassword(remainingAttempts: remainingAttempts)
        case .blocked(let until): .blocked(until: until)
        }
    }

    private func applyPendingReauthorization() async {
        if case .enableDestroy(let threshold) = pendingReauthorization {
            await applyDestroyThreshold(threshold)
        }
        pendingReauthorization = nil
    }

    private func applyDestroyThreshold(_ threshold: Int?) async {
        let stages = settings.lockoutPolicy.stages
        guard let policy = try? LockoutPolicy(stages: stages, destroyAfterTotalFailures: threshold) else { return }
        await apply { $0.lockoutPolicy = policy }
    }

    private func setStages(_ stages: [LockoutStage], as preset: LockoutPolicy.Preset? = nil) async {
        guard let policy = try? LockoutPolicy(stages: stages, destroyAfterTotalFailures: destroyThreshold) else {
            return
        }
        await apply { $0.lockoutPolicy = policy }
        if let preset {
            self.preset = preset
        }
    }

    /// Jede Änderung verlangt die offene Sperre, auch wenn die Oberfläche sie gar nicht anbietet.
    private func apply(_ change: @escaping @Sendable (inout AppSettings) -> Void) async {
        guard gate == .unlocked else { return }
        do {
            settings = try await service.updateSettings(change)
        } catch {
            failure = FailureReason(error)
        }
    }
}
