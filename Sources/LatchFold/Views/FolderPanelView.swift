import AppKit
import LatchFoldAppKit
import SwiftUI

/// Das Panel eines Ordners. Es fragt immer zuerst nach Touch ID, Passwort oder
/// Wiederherstellungscode und tut erst danach, wofür es geöffnet wurde.
struct FolderPanelView: View {
    @ObservedObject var model: FolderPanelModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WindowHeader(symbol: "lock.fill", title: title, subtitle: model.folder.location)
            content
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 440)
        .frame(minHeight: 300)
        .onChange(of: model.openedFolder) { _, folder in
            if let folder {
                NSWorkspace.shared.open(folder)
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .finished, model.closesWhenFinished {
                close()
            }
        }
    }

    private var name: String {
        model.folder.name
    }

    private var title: String {
        switch model.purpose {
        case .open: loc("panel.title.open", name)
        case .changePassword: loc("panel.title.changePassword", name)
        case .newRecoveryCodes: loc("panel.title.newRecoveryCodes", name)
        case .removeProtection: loc("panel.title.removeProtection", name)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .authentication:
            authentication
        case .newPassword:
            Text(loc("panel.newPassword.intro")).fixedSize(horizontal: false, vertical: true)
            NewPasswordFields(input: $model.newPassword, onSubmit: saveNewPassword)
            ButtonRow(leading: { cancelButton }, trailing: {
                Button(loc("panel.newPassword.save"), action: saveNewPassword)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.newPassword.isValid || model.isBusy)
            })
        case .working:
            WorkingView(text: loc("panel.working", name), progress: model.progress)
        case .recoveryCodes:
            Text(loc("panel.codes.intro")).fixedSize(horizontal: false, vertical: true)
            RecoveryCodesView(folderName: name, codes: model.recoveryCodes)
            Toggle(loc("codes.stored"), isOn: $model.storedRecoveryCodes)
            ButtonRow(leading: {}, trailing: {
                Button(loc("button.done"), action: model.confirmRecoveryCodes)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.storedRecoveryCodes)
            })
        case .replacedVolume:
            NoticeBox(kind: .warning, text: loc("panel.replaced.text", name))
            ButtonRow(leading: { cancelButton }, trailing: {
                Button(loc("panel.replaced.open")) {
                    Task { await model.openReplacedVolume() }
                }
                .disabled(model.isBusy)
            })
        case .finished:
            OutcomeView(symbol: "checkmark.circle.fill", tint: .green, title: finishedTitle, detail: finishedDetail)
            doneButton
        case .destroyed:
            OutcomeView(symbol: "trash.fill", tint: .red, title: loc("panel.destroyed.title", name),
                        detail: loc("panel.destroyed.detail"))
            doneButton
        case .failed(let reason):
            OutcomeView(symbol: "xmark.octagon.fill", tint: .red, title: loc("panel.failed.title"),
                        detail: reason.message)
            doneButton
        }
    }

    @ViewBuilder private var authentication: some View {
        if model.purpose == .removeProtection {
            NoticeBox(kind: .info, text: loc("panel.removeProtection.intro"))
        }
        if model.offersTouchID {
            Button(action: useTouchID) {
                Label(loc(model.purpose == .open ? "panel.touchID.unlock" : "panel.touchID.continue"),
                      systemImage: "touchid")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!model.canUseTouchID || model.isBusy)
            Text(loc("panel.orPassword")).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        secretField
        Text(feedbackText ?? " ")
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(feedbackText == nil)
        Button(loc(model.usesRecoveryCode ? "panel.usePassword" : "panel.useRecoveryCode")) {
            model.usesRecoveryCode.toggle()
        }
        .buttonStyle(.link)
        ButtonRow(leading: { cancelButton }, trailing: {
            if model.isBusy {
                ProgressView().controlSize(.small).accessibilityLabel(loc("panel.checking"))
            }
            Button(submitLabel, action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSubmit || model.isBusy)
        })
    }

    @ViewBuilder private var secretField: some View {
        Group {
            if model.usesRecoveryCode {
                TextField(loc("panel.recoveryCode"), text: $model.recoveryCode, prompt: Text(verbatim: "XXXX-XXXX-XXXX"))
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
            } else {
                SecureField(loc("panel.password"), text: $model.password)
                    .textContentType(.password)
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(model.isBlocked)
        .onSubmit(submit)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.red, lineWidth: hasWrongSecret ? 1.5 : 0))
    }

    private var hasWrongSecret: Bool {
        switch model.feedback {
        case .wrongPassword, .wrongRecoveryCode, .invalidRecoveryCode: true
        case .none, .blocked, .touchIDFailed: false
        }
    }

    private var feedbackText: String? {
        switch model.feedback {
        case .none:
            nil
        case .wrongPassword(let remainingAttempts):
            loc("panel.wrongPassword", count: remainingAttempts)
        case .wrongRecoveryCode(let remainingAttempts):
            loc("panel.wrongRecoveryCode", count: remainingAttempts)
        case .invalidRecoveryCode:
            loc("panel.invalidRecoveryCode")
        case .blocked(let until, let failures):
            loc("panel.blocked", failures, name, Format.time(until))
        case .touchIDFailed:
            loc("panel.touchIDFailed")
        }
    }

    private var submitLabel: String {
        switch model.purpose {
        case .open: loc("panel.unlock")
        case .changePassword, .newRecoveryCodes: loc("button.continue")
        case .removeProtection: loc("panel.removeProtection")
        }
    }

    private var finishedTitle: String {
        switch model.purpose {
        case .open: loc("panel.finished.open", name)
        case .changePassword: loc("panel.finished.changePassword")
        case .newRecoveryCodes: loc("panel.finished.newRecoveryCodes")
        case .removeProtection: loc("panel.finished.removeProtection", name)
        }
    }

    /// Nach einem Wiederherstellungscode steht hier, wie viele noch übrig sind.
    private var finishedDetail: String? {
        model.recoveryCodesLeft.map { loc("panel.codeUsed", count: $0) }
    }

    private var cancelButton: some View {
        Button(loc("button.cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
    }

    private var doneButton: some View {
        ButtonRow(leading: {}, trailing: {
            Button(loc("button.done"), action: close).keyboardShortcut(.defaultAction)
        })
    }

    private func submit() {
        Task { await model.submit() }
    }

    private func useTouchID() {
        Task { await model.useTouchID() }
    }

    private func saveNewPassword() {
        Task { await model.saveNewPassword() }
    }
}
