import LatchFoldAppKit
import SwiftUI

/// Erster Start: App-Passwort setzen, Finder-Erweiterung einschalten.
struct FirstRunView: View {
    @ObservedObject var model: FirstRunModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WindowHeader(symbol: "lock.fill", title: loc("firstRun.title"), subtitle: loc("firstRun.subtitle"))
            switch model.step {
            case .password: password
            case .finderExtension, .finished: finderExtension
            }
        }
        .padding(20)
        .frame(width: 500, height: 440)
        .onChange(of: model.step) { _, step in
            if step == .finished {
                close()
            }
        }
    }

    @ViewBuilder private var password: some View {
        Text(loc("firstRun.password.intro")).fixedSize(horizontal: false, vertical: true)
        NewPasswordFields(input: $model.input, onSubmit: savePassword)
        if let failure = model.failure {
            Text(failure.message).font(.callout).foregroundStyle(.red)
        }
        Spacer(minLength: 0)
        ButtonRow(leading: {
            Button(loc("button.cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
        }, trailing: {
            Button(loc("button.continue"), action: savePassword)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSavePassword)
        })
    }

    @ViewBuilder private var finderExtension: some View {
        Text(loc("firstRun.extension.intro")).fixedSize(horizontal: false, vertical: true)
        StatusRow(isDone: model.isExtensionEnabled,
                  text: loc(model.isExtensionEnabled ? "firstRun.extension.enabled" : "firstRun.extension.disabled"))
        if !model.isExtensionEnabled {
            Text(loc("firstRun.extension.howTo")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(loc("firstRun.extension.open"), action: model.openExtensionSettings)
        }
        Divider()
        StatusRow(isDone: model.loginItem == .registered,
                  text: loc(model.loginItem == .registered ? "firstRun.loginItem.registered" : "firstRun.loginItem.failed"))
        Spacer(minLength: 0)
        ButtonRow(leading: {}, trailing: {
            Button(loc(model.isExtensionEnabled ? "button.done" : "firstRun.later"), action: model.finish)
                .keyboardShortcut(.defaultAction)
        })
        .task {
            // Der Schalter liegt in den Systemeinstellungen. Der Stand wird hier nachgeführt.
            while !Task.isCancelled {
                model.refreshExtensionState()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func savePassword() {
        Task { await model.savePassword() }
    }
}

/// Eine Zeile mit Haken oder Warnzeichen.
struct StatusRow: View {
    let isDone: Bool
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isDone ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(isDone ? .green : .orange)
        }
    }
}
