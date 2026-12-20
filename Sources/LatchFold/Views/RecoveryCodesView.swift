import AppKit
import SwiftUI

/// Die Wiederherstellungscodes in zwei Spalten, mit Kopieren, Sichern und Drucken.
struct RecoveryCodesView: View {
    let folderName: String
    let codes: [String]

    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(Array(codes.enumerated()), id: \.offset) { index, code in
                    HStack(spacing: 8) {
                        Text("\(index + 1).").foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                        Text(code).textSelection(.enabled)
                    }
                    .font(.system(.body, design: .monospaced))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc("codes.accessibility", index + 1, code))
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(loc("codes.copy"), action: copy)
                Button(loc("codes.save"), action: save)
                Button(loc("codes.print"), action: print)
            }
        }
    }

    /// Der Text für Zwischenablage, Datei und Ausdruck.
    private var document: String {
        let lines = codes.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return ([loc("codes.documentTitle", folderName), ""] + lines + ["", loc("codes.documentNote")])
            .joined(separator: "\n") + "\n"
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(document, forType: .string)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = loc("codes.fileName", folderName) + ".txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try document.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func print() {
        let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 400))
        page.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        page.string = document
        NSPrintOperation(view: page).run()
    }
}
