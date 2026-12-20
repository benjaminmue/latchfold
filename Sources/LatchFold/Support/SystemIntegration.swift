import FinderSync
import LatchFoldAppKit
import LocalAuthentication
import ServiceManagement

/// Touch ID über den Dialog des Systems.
struct LocalBiometry: BiometricAuthenticating {
    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        let granted = try? await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: reason
        )
        return granted ?? false
    }
}

/// Finder-Erweiterung und Anmeldeobjekt.
@MainActor
final class SystemIntegration: SystemIntegrating {
    var isFinderExtensionEnabled: Bool {
        FIFinderSyncController.isExtensionEnabled
    }

    func showFinderExtensionSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    func registerLoginItem() throws {
        guard SMAppService.mainApp.status != .enabled else { return }
        try SMAppService.mainApp.register()
    }
}
