import LatchFoldAppKit
import SwiftUI

/// Erneute Anmeldung mit App-Passwort oder Touch ID, bevor eine heikle Änderung gilt:
/// "Ordner vernichten" einschalten oder die Sperre eines Ordners aufheben.
struct ReauthorizationSheet: View {
    @ObservedObject var model: SettingsModel
    let request: SettingsModel.Reauthorization
    @State private var password = ""

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 32)).foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(text).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.offersTouchID {
                Button {
                    Task { await model.confirmReauthorizationWithTouchID(reason: loc("touchid.reason.confirm")) }
                } label: {
                    Label(loc("panel.touchID.continue"), systemImage: "touchid")
                }
            }
            AppPasswordPrompt(model: model, submitLabel: confirmLabel, password: $password) {
                let entered = password
                password = ""
                Task { await model.confirmReauthorization(password: entered) }
            }
            Button(loc("button.cancel"), role: .cancel, action: model.cancelReauthorization)
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 360)
    }

    private var symbol: String {
        switch request {
        case .enableDestroy: "exclamationmark.triangle.fill"
        case .unblock: "lock.badge.clock"
        }
    }

    private var tint: Color {
        switch request {
        case .enableDestroy: .red
        case .unblock: .latch
        }
    }

    private var title: String {
        switch request {
        case .enableDestroy: loc("settings.destroy.confirm.title")
        case .unblock(let folder): loc("settings.unblock.confirm.title", folder.name)
        }
    }

    private var text: String {
        switch request {
        case .enableDestroy: loc("settings.destroy.confirm.text")
        case .unblock: loc("settings.unblock.confirm.text")
        }
    }

    private var confirmLabel: String {
        switch request {
        case .enableDestroy: loc("settings.destroy.confirm.enable")
        case .unblock: loc("settings.folders.unblock")
        }
    }
}
