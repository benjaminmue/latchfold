import LatchFoldAppKit
import SwiftUI

/// Das Einstellungsfenster. Zuerst die Sperre, dahinter fünf Bereiche.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Group {
            switch model.gate {
            case .locked: SettingsGateView(model: model)
            case .unlocked: sections
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private var sections: some View {
        NavigationSplitView {
            List(SettingsModel.Section.allCases, id: \.self, selection: $model.section) { section in
                Label(section.title, systemImage: section.symbol).tag(section)
            }
            .navigationSplitViewColumnWidth(200)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                detail
                if let failure = model.failure {
                    Text(failure.message).font(.callout).foregroundStyle(.red).padding([.horizontal, .bottom], 20)
                }
            }
            .navigationTitle(model.section.title)
        }
        .sheet(item: Binding(
            get: { model.pendingReauthorization.map(PendingReauthorization.init) },
            set: { if $0 == nil { model.cancelReauthorization() } }
        )) { pending in
            ReauthorizationSheet(model: model, request: pending.request)
        }
    }

    /// Macht die offene Anfrage zum Auslöser des Sheets.
    private struct PendingReauthorization: Identifiable {
        let request: SettingsModel.Reauthorization
        var id: String { String(describing: request) }
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .folders: FoldersSection(model: model)
        case .wrongPassword: WrongPasswordSection(model: model)
        case .autoLock: AutoLockSection(model: model)
        case .security: SecuritySection(model: model)
        case .updates: UpdatesSection(model: model)
        }
    }
}

extension SettingsModel.Section {
    var title: String {
        loc("settings.section." + rawValue)
    }

    var symbol: String {
        switch self {
        case .folders: "folder.badge.gearshape"
        case .wrongPassword: "exclamationmark.lock"
        case .autoLock: "timer"
        case .security: "touchid"
        case .updates: "arrow.down.circle"
        }
    }
}

/// "Die Einstellungen von LatchFold sind gesperrt": Touch ID oder App-Passwort.
struct SettingsGateView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Color.latch)
                .accessibilityHidden(true)
            Text(loc("settings.gate.title")).font(.title3.weight(.semibold))
            if model.offersTouchID {
                Button {
                    Task { await model.unlockWithTouchID(reason: loc("touchid.reason.settings")) }
                } label: {
                    Label(loc("panel.touchID.unlock"), systemImage: "touchid").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                Text(loc("panel.orPassword")).font(.callout).foregroundStyle(.secondary)
            }
            AppPasswordPrompt(model: model, submitLabel: loc("panel.unlock"), password: $model.gatePassword) {
                Task { await model.unlock() }
            }
        }
        .frame(width: 300)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// App-Passwort mit Rückmeldung. Dient der Sperre und der erneuten Anmeldung.
struct AppPasswordPrompt: View {
    @ObservedObject var model: SettingsModel
    let submitLabel: String
    @Binding var password: String
    let submit: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            SecureField(loc("settings.appPassword"), text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
                .onSubmit(submit)
            Text(feedbackText ?? " ").font(.callout).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(feedbackText == nil)
            Button(submitLabel, action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || model.isBusy)
        }
    }

    private var feedbackText: String? {
        switch model.gateFeedback {
        case .none: nil
        case .wrongPassword(let remainingAttempts): loc("panel.wrongPassword", count: remainingAttempts)
        case .blocked(let until): loc("settings.gate.blocked", Format.time(until))
        case .touchIDFailed: loc("panel.touchIDFailed")
        }
    }
}

/// Rahmen eines Bereichs: scrollbarer Inhalt mit einheitlichem Rand.
struct SectionPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }
}

/// Taste in einer Tabellenzeile: ein Symbol, der Name als Tooltip und für VoiceOver.
private struct RowButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(title)
    }
}

struct FoldersSection: View {
    @ObservedObject var model: SettingsModel
    /// Zeichen, die in der Spalte "Ort" bei üblicher Fensterbreite Platz haben.
    private static let locationLimit = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Table(model.folders) {
                TableColumn(loc("settings.folders.folder")) { folder in
                    Label(folder.name, systemImage: folder.state == .unlocked ? "lock.open.fill" : "lock.fill")
                        .help(folder.name)
                }
                .width(min: 100, ideal: 125)
                TableColumn(loc("settings.folders.location")) { folder in
                    Text(DisplayPath.short(folder.location, limit: Self.locationLimit)).truncationMode(.middle).help(folder.location)
                }
                .width(min: 100, ideal: 140)
                TableColumn(loc("settings.folders.state")) { folder in
                    Text(stateText(of: folder))
                }
                .width(min: 70, ideal: 80)
                // Die Taste steht in der letzten Spalte statt in einer eigenen. Die Tabelle legt
                // die Spalten in ihrer Wunschbreite an und staucht sie nicht: zusammen müssen die
                // Wunschbreiten in das Fenster in seiner Anfangsgrösse passen.
                TableColumn(loc("settings.folders.size")) { folder in
                    HStack(spacing: 6) {
                        Text(folder.sizeBytes.map(Format.size) ?? "")
                        Spacer(minLength: 0)
                        if folder.state == .blocked {
                            Button(loc("settings.folders.unblock")) { model.requestUnblock(folder.id) }
                                .controlSize(.small)
                        }
                        if folder.state == .offline {
                            RowButton(title: loc("settings.folders.forget"), symbol: "trash") {
                                Task { await model.forget(folder.id) }
                            }
                        } else {
                            RowButton(title: loc("settings.folders.reveal"), symbol: "magnifyingglass") {
                                NSWorkspace.shared.activateFileViewerSelecting([folder.revealURL])
                            }
                        }
                    }
                }
                .width(min: 85, ideal: 90)
            }
            .overlay {
                if model.folders.isEmpty {
                    Text(loc("settings.folders.empty")).foregroundStyle(.secondary)
                }
            }
            // Ohne `fixedSize`: neben der Tabelle meldet die Spalte sonst eine unbegrenzte
            // Wunschhöhe, und die geteilte Ansicht wächst im echten Fenster über dessen Rand hinaus.
            Text(loc("settings.folders.footer")).font(.callout).foregroundStyle(.secondary)
        }
        .padding(20)
        .task {
            // Zustände ändern sich ausserhalb des Fensters: Entsperren, automatische Sperre.
            while !Task.isCancelled {
                await model.refreshFolders()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func stateText(of folder: FolderSummary) -> String {
        if folder.state == .blocked, let until = folder.blockedUntil {
            return loc("settings.folders.blockedUntil", Format.time(until))
        }
        return folder.state.label
    }
}

struct AutoLockSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SectionPage {
            Toggle(loc("settings.autoLock.sleep"), isOn: .constant(true)).disabled(true)
            Toggle(loc("settings.autoLock.restart"), isOn: .constant(true)).disabled(true)
            HStack {
                Toggle(loc("settings.autoLock.idle.before"), isOn: Binding(
                    get: { model.settings.idleLockEnabled },
                    set: { enabled in Task { await model.setIdleLock(enabled: enabled) } }
                ))
                NumberField(label: loc("settings.autoLock.idle.minutesLabel"), value: model.settings.idleLockMinutes) { minutes in
                    Task { await model.setIdleLock(minutes: minutes) }
                }
                .disabled(!model.settings.idleLockEnabled)
                Text(loc("settings.autoLock.idle.after"))
            }
            Text(loc("settings.autoLock.explanation")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SecuritySection: View {
    @ObservedObject var model: SettingsModel
    @State private var isChangingPassword = false

    var body: some View {
        SectionPage {
            Toggle(loc("settings.security.requirePassword"), isOn: Binding(
                get: { model.settings.requireAppPassword },
                set: { required in Task { await model.setRequireAppPassword(required) } }
            ))
            Toggle(loc("settings.security.touchID"), isOn: Binding(
                get: { model.settings.touchIDForSettings },
                set: { enabled in Task { await model.setTouchIDForSettings(enabled) } }
            ))
            .disabled(!model.isBiometryAvailable)
            Text(loc(model.isBiometryAvailable ? "settings.security.touchID.note" : "settings.security.touchID.unavailable"))
                .font(.callout).foregroundStyle(.secondary)
            Button(loc("settings.security.changePassword")) { isChangingPassword = true }
        }
        .sheet(isPresented: $isChangingPassword) {
            ChangeAppPasswordSheet(model: model) { isChangingPassword = false }
        }
    }
}

struct ChangeAppPasswordSheet: View {
    @ObservedObject var model: SettingsModel
    let close: () -> Void
    @State private var current = ""
    @State private var input = NewPasswordInput()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(loc("settings.security.changePassword.title")).font(.headline)
            SecureField(loc("settings.security.currentPassword"), text: $current)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
            NewPasswordFields(input: $input, onSubmit: save)
            if case .wrongPassword(let remainingAttempts) = model.gateFeedback {
                Text(loc("panel.wrongPassword", count: remainingAttempts)).font(.callout).foregroundStyle(.red)
            } else if case .blocked(let until) = model.gateFeedback {
                Text(loc("settings.gate.blocked", Format.time(until))).font(.callout).foregroundStyle(.red)
            }
            ButtonRow(leading: {
                Button(loc("button.cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
            }, trailing: {
                Button(loc("panel.newPassword.save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(current.isEmpty || !input.isValid || model.isBusy)
            })
        }
        .padding(20)
        .frame(width: 400)
    }

    private func save() {
        Task {
            if await model.changeAppPassword(current: current, new: input) {
                close()
            }
            current = ""
        }
    }
}

struct UpdatesSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SectionPage {
            Toggle(loc("settings.updates.daily"), isOn: Binding(
                get: { model.settings.checkForUpdatesDaily },
                set: { enabled in Task { await model.setCheckForUpdatesDaily(enabled) } }
            ))
            Button(loc("settings.updates.checkNow")) {}.disabled(true)
            Text(loc("settings.updates.note")).font(.callout).foregroundStyle(.secondary)
            Text(loc("settings.updates.version", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Zahlenfeld, das erst beim Bestätigen oder Verlassen speichert.
struct NumberField: View {
    let label: String
    let value: Int
    let commit: (Int) -> Void
    @State private var draft: Int?
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(label, value: Binding(get: { draft ?? value }, set: { draft = $0 }), format: .number.grouping(.never))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 64)
            .focused($isFocused)
            .onSubmit(apply)
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    apply()
                }
            }
            .accessibilityLabel(label)
    }

    private func apply() {
        guard let pending = draft else { return }
        draft = nil
        if pending != value {
            commit(pending)
        }
    }
}
