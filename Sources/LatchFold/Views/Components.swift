import LatchFoldAppKit
import LatchFoldCore
import SwiftUI

extension Color {
    /// Amber des Riegels. Nur für das Schloss-Symbol, nie für Schaltflächen.
    static let latch = Color(red: 0xF2 / 255, green: 0xA9 / 255, blue: 0x3B / 255)
}

/// Breite einzeiliger Texte, für Spalten, die sich nach ihrem Inhalt richten.
enum TextWidth {
    /// In der Schrift von Tabellen, Fliesstext und Links.
    static func body(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }
}

/// Kopf eines Fensters: Riegel-Symbol, Titel und eine Zeile darunter.
struct WindowHeader: View {
    let symbol: String
    let title: String
    var subtitle: String?
    /// Ort eines Ordners. Gezeigt wird die kurze Form, der ganze Pfad steht im Tooltip.
    var path: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(Color.latch)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                if let path {
                    Text(DisplayPath.short(path)).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(path)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Hinweis oder Warnung in einem Kasten.
struct NoticeBox: View {
    enum Kind {
        case warning, info

        var symbol: String {
            self == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill"
        }

        var tint: Color {
            self == .warning ? .orange : .blue
        }
    }

    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind.symbol).foregroundStyle(kind.tint).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(kind.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// Neues Passwort mit Wiederholung, Stärkeanzeige und Fehlermeldung.
struct NewPasswordFields: View {
    @Binding var input: NewPasswordInput
    var onSubmit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField(loc("password.new"), text: $input.password)
                .textContentType(.newPassword)
            SecureField(loc("password.confirm"), text: $input.confirmation)
                .textContentType(.newPassword)
                .onSubmit(onSubmit)
            StrengthMeter(strength: input.strength, isEmpty: input.password.isEmpty)
            Text(problemText ?? " ")
                .font(.callout)
                .foregroundStyle(.red)
                .accessibilityHidden(problemText == nil)
        }
        .textFieldStyle(.roundedBorder)
    }

    private var problemText: String? {
        switch input.problem {
        case .tooShort(let minimum): loc("password.tooShort", minimum)
        case .mismatch: loc("password.mismatch")
        case nil: nil
        }
    }
}

/// Vier Segmente und ein Wort. Die Stärke steht auch als Text da, nicht nur als Farbe.
struct StrengthMeter: View {
    let strength: PasswordStrength
    let isEmpty: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(PasswordStrength.allCases, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(!isEmpty && level <= strength ? tint : Color.secondary.opacity(0.2))
                        .frame(height: 5)
                }
            }
            .frame(width: 160)
            Text(isEmpty ? "" : label).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc("password.strength"))
        .accessibilityValue(isEmpty ? "" : label)
    }

    private var label: String {
        switch strength {
        case .weak: loc("password.strength.weak")
        case .fair: loc("password.strength.fair")
        case .good: loc("password.strength.good")
        case .strong: loc("password.strength.strong")
        }
    }

    private var tint: Color {
        switch strength {
        case .weak: .red
        case .fair: .orange
        case .good: .yellow
        case .strong: .green
        }
    }
}

/// Fortschritt eines Vorgangs, der Dateien kopiert und prüft.
struct WorkingView: View {
    let text: String
    let progress: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
            ProgressView(value: progress)
                .accessibilityLabel(text)
            Text(loc("working.doNotClose")).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Ergebnis mit Symbol: erledigt, fehlgeschlagen, vernichtet.
struct OutcomeView: View {
    let symbol: String
    let tint: Color
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(tint).accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
            if let detail {
                Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Untere Zeile eines Fensters: links Abbrechen oder Zurück, rechts die Hauptaktion.
struct ButtonRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack {
            leading
            Spacer()
            trailing
        }
    }
}
