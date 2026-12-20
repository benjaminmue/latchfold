#if DEBUG
    import AppKit
    import LatchFoldAppKit

    /// Prüft das echte Einstellungsfenster, so wie es auf dem Bildschirm steht. Die Bilder aus
    /// `EndToEndSnapshots` entstehen ohne sichtbares Fenster und haben einen Fehler nicht
    /// gezeigt, bei dem die geteilte Ansicht im echten Fenster über dessen Rand hinauswuchs.
    ///
    /// Mit `LATCHFOLD_E2E_WINDOW_SNAPSHOTS=<ordner>` öffnet der Haken die Sperre mit dem
    /// App-Passwort aus `LATCHFOLD_E2E_PASSWORD`, geht durch alle Bereiche, vermisst jeden und
    /// legt je ein Bild des Fensters ab. Das Ergebnis steht im Protokoll (`LATCHFOLD_E2E_LOG`).
    @MainActor
    enum EndToEndWindowCheck {
        /// Zeit, die SwiftUI für Aufbau und Layout eines Bereichs bekommt.
        private static let settleTime = Duration.milliseconds(1200)
        /// So lange bleibt ein vermessener Bereich stehen, damit das Skript den Bildschirm
        /// abbilden kann.
        private static let holdTime = Duration.milliseconds(900)

        static func runIfRequested(model: SettingsModel, window: NSWindow?) {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment["LATCHFOLD_E2E_WINDOW_SNAPSHOTS"], let window else { return }
            let output = URL(fileURLWithPath: path, isDirectory: true)
            Task {
                try? await Task.sleep(for: settleTime)
                report("gate", window: window, output: output, expectedRows: 0)
                model.gatePassword = environment["LATCHFOLD_E2E_PASSWORD"] ?? ""
                await model.unlock()
                for section in SettingsModel.Section.allCases where model.gate == .unlocked {
                    model.section = section
                    try? await Task.sleep(for: settleTime)
                    // Die Seitenleiste zeigt jeden Bereich, die Tabelle dazu jeden Ordner.
                    let rows = SettingsModel.Section.allCases.count + (section == .folders ? model.folders.count : 0)
                    report(section.rawValue, window: window, output: output, expectedRows: rows)
                    try? await Task.sleep(for: holdTime)
                }
                EndToEndHook.log("window check finished gate=\(model.gate) folders=\(model.folders.count)")
            }
        }

        private static func report(_ name: String, window: NSWindow, output: URL, expectedRows: Int) {
            guard let content = window.contentView, let frame = content.superview else { return }
            var problems = overflowing(in: content, limit: content.convert(content.bounds, to: nil))
            let rows = visibleRowCount(in: content)
            if rows < expectedRows {
                problems.append("\(rows) visible rows, expected \(expectedRows)")
            }
            problems += cutOffTables(in: content)
            if let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: output.appendingPathComponent("window-\(name).png"))
            }
            EndToEndHook.log(
                problems.isEmpty
                    ? "window ok \(name) title=\(window.title)"
                    : "window broken \(name): \(problems.joined(separator: "; "))"
            )
        }

        /// Ansichten, die über den Inhalt des Fensters hinausragen. Was in einer Rollansicht
        /// liegt, darf grösser sein und zählt nicht.
        private static func overflowing(in view: NSView, limit: NSRect) -> [String] {
            view.subviews.filter { !$0.isHidden }.flatMap { child -> [String] in
                let frame = child.convert(child.bounds, to: nil)
                if !limit.insetBy(dx: -1, dy: -1).contains(frame) {
                    return ["\(type(of: child)) \(frame) outside \(limit)"]
                }
                return child is NSClipView ? [] : overflowing(in: child, limit: limit)
            }
        }

        /// Tabellen, deren Spalten breiter sind als ihr sichtbarer Teil: die letzte Spalte wäre
        /// nur durch Rollen zu erreichen.
        private static func cutOffTables(in view: NSView) -> [String] {
            let own = (view as? NSTableView).flatMap { table -> String? in
                let hidden = table.bounds.width - table.visibleRect.width
                return hidden > 1 ? "table columns are \(Int(hidden)) pt wider than the window shows" : nil
            }
            return (own.map { [$0] } ?? []) + view.subviews.flatMap(cutOffTables(in:))
        }

        /// Zeilen aller Listen und Tabellen, die im sichtbaren Teil des Fensters liegen.
        private static func visibleRowCount(in view: NSView) -> Int {
            let own = (view as? NSTableView).map { table in
                table.rows(in: table.visibleRect).length
            } ?? 0
            return own + view.subviews.map(visibleRowCount(in:)).reduce(0, +)
        }
    }
#endif
