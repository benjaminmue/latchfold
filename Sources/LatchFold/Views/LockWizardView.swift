import LatchFoldAppKit
import SwiftUI

/// Der Assistent "Mit LatchFold sperren": Passwort, Bestätigung, Wiederherstellungscodes.
struct LockWizardView: View {
    @ObservedObject var model: LockWizardModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WindowHeader(symbol: "lock.fill", title: loc("wizard.title", model.folderName),
                         subtitle: model.folder.deletingLastPathComponent().path)
            if let step = model.numberedStep {
                ProgressView(value: Double(step), total: 3)
                    .accessibilityLabel(loc("wizard.step", step))
                Text(loc("wizard.step", step)).font(.callout).foregroundStyle(.secondary)
            }
            content
            Spacer(minLength: 0)
            buttons
        }
        .padding(20)
        .frame(width: 520, height: 540)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .notice:
            notice
        case .password:
            Text(loc("wizard.password.intro")).fixedSize(horizontal: false, vertical: true)
            NewPasswordFields(input: $model.input, onSubmit: advance)
        case .acknowledgement:
            NoticeBox(kind: .warning, text: loc("wizard.warning"))
            Toggle(loc("wizard.savedInPasswordManager"), isOn: $model.savedInPasswordManager)
            if model.advice.touchIDAvailable {
                Toggle(loc("wizard.allowTouchID"), isOn: $model.allowTouchID)
            }
        case .recoveryCodes:
            Text(loc("wizard.codes.intro")).fixedSize(horizontal: false, vertical: true)
            RecoveryCodesView(folderName: model.folderName, codes: model.recoveryCodes)
            Toggle(loc("codes.stored"), isOn: $model.storedRecoveryCodes)
        case .working:
            WorkingView(text: loc("wizard.working", model.folderName), progress: model.progress)
        case .done:
            OutcomeView(symbol: "checkmark.circle.fill", tint: .green,
                        title: loc("wizard.done.title", model.folderName), detail: loc("wizard.done.detail"))
        case .failed(let reason):
            OutcomeView(symbol: "xmark.octagon.fill", tint: .red,
                        title: loc("wizard.failed.title", model.folderName), detail: reason.message)
        }
    }

    @ViewBuilder private var notice: some View {
        if let service = model.advice.syncService {
            NoticeBox(kind: .warning, text: loc("wizard.notice.sync", service.displayName))
        }
        if model.advice.needsFolderAccessPrompt {
            NoticeBox(kind: .info, text: loc("wizard.notice.folderAccess"))
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.step {
        case .done, .failed:
            ButtonRow(leading: {}, trailing: {
                Button(loc("button.done"), action: close).keyboardShortcut(.defaultAction)
            })
        case .working:
            EmptyView()
        default:
            ButtonRow(leading: {
                Button(loc("button.cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
            }, trailing: {
                if model.canGoBack {
                    Button(loc("button.back"), action: model.goBack)
                }
                Button(model.step == .recoveryCodes ? loc("wizard.lockFolder") : loc("button.continue"),
                       action: advance)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canContinue)
            })
        }
    }

    private func advance() {
        Task { await model.advance() }
    }
}
