import LatchFoldAppKit
import LatchFoldCore
import SwiftUI

/// Bereich "Falsches Passwort": Stufen der Sperre und das Vernichten nach N Fehlversuchen.
struct WrongPasswordSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SectionPage {
            Picker(loc("settings.lockout.preset"), selection: Binding(
                get: { model.preset },
                set: { preset in Task { await model.select(preset) } }
            )) {
                Text(loc("settings.lockout.preset.standard")).tag(LockoutPolicy.Preset.standard)
                Text(loc("settings.lockout.preset.escalating")).tag(LockoutPolicy.Preset.escalating)
                Text(loc("settings.lockout.preset.custom")).tag(LockoutPolicy.Preset.custom)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            stages
            if model.preset != .custom {
                Text(loc("settings.lockout.editHint")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(loc("settings.lockout.explanation")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            destroy
        }
    }

    /// Die Stufen sind bei jeder Regel bearbeitbar. Wer an einer Vorgabe etwas ändert, hat
    /// damit eine eigene Regel: das Modell wechselt dann auf "Eigene" und behält die Werte.
    @ViewBuilder private var stages: some View {
        ForEach(Array(model.stages.enumerated()), id: \.offset) { index, stage in
            HStack {
                // Die Texte einer Stufe brechen nie um: eine Stufe ist eine Zeile. Was nicht
                // passt, ragt über den Rand, und das findet die Prüfung des echten Fensters.
                Text(loc(index == 0 ? "settings.lockout.stage.first" : "settings.lockout.stage.next")).fixedSize()
                NumberField(label: loc("settings.lockout.stage.attemptsLabel", index + 1), value: stage.attempts,
                            commit: set(index, stage) { $0.attempts = $1 })
                Text(loc("settings.lockout.stage.middle")).fixedSize()
                NumberField(label: loc("settings.lockout.stage.durationLabel", index + 1), value: stage.amount,
                            commit: set(index, stage) { $0.amount = $1 })
                Picker(loc("settings.lockout.stage.unitLabel", index + 1), selection: Binding(
                    get: { stage.unit },
                    set: { unit in set(index, stage) { $0.unit = $1 }(unit) }
                )) {
                    ForEach(LockoutUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                if model.stages.count > 1 {
                    Button {
                        Task { await model.removeStage(at: index) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(loc("settings.lockout.stage.remove", index + 1))
                }
            }
        }
        Button(loc("settings.lockout.addStage")) {
            Task { await model.addStage() }
        }
    }

    /// Übernimmt einen geänderten Wert in die Stufe und speichert sie.
    private func set<Value>(
        _ index: Int, _ stage: LockoutStageDraft, _ change: @escaping (inout LockoutStageDraft, Value) -> Void
    ) -> (Value) -> Void {
        { value in
            var draft = stage
            change(&draft, value)
            Task { await model.setStage(at: index, to: draft) }
        }
    }

    @ViewBuilder private var destroy: some View {
        HStack {
            Toggle(loc("settings.destroy.before"), isOn: Binding(
                get: { model.destroyThreshold != nil },
                set: { enabled in Task { await model.setDestroy(enabled: enabled, threshold: threshold) } }
            ))
            NumberField(label: loc("settings.destroy.thresholdLabel"), value: threshold) { value in
                Task { await model.setDestroy(enabled: true, threshold: value) }
            }
            .disabled(model.destroyThreshold == nil)
            Text(loc("settings.destroy.after"))
        }
        Text(loc("settings.destroy.note")).font(.callout).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var threshold: Int {
        model.destroyThreshold ?? SettingsModel.defaultDestroyThreshold
    }
}

extension LockoutUnit {
    var title: String {
        switch self {
        case .minutes: loc("settings.lockout.unit.minutes")
        case .hours: loc("settings.lockout.unit.hours")
        case .days: loc("settings.lockout.unit.days")
        }
    }
}
