#if DEBUG
    import AppKit
    import LatchFoldAppKit
    import LatchFoldCore

    /// Prüft das echte Einstellungsfenster, so wie es auf dem Bildschirm steht. Die Bilder aus
    /// `EndToEndSnapshots` entstehen ohne sichtbares Fenster und haben einen Fehler nicht
    /// gezeigt, bei dem die geteilte Ansicht im echten Fenster über dessen Rand hinauswuchs.
    ///
    /// Mit `LATCHFOLD_E2E_WINDOW_SNAPSHOTS=<ordner>` öffnet der Haken die Sperre mit dem
    /// App-Passwort aus `LATCHFOLD_E2E_PASSWORD`, geht durch alle Bereiche, vermisst jeden und
    /// legt je ein Bild des Fensters ab. Danach zieht er das Fenster breit und vermisst die
    /// Ordnerliste noch einmal, und er hebt die Sperre eines blockierten Ordners auf, wie es die
    /// Taste in der Liste tut. Das Ergebnis steht im Protokoll (`LATCHFOLD_E2E_LOG`).
    @MainActor
    enum EndToEndWindowCheck {
        /// Zeit, die SwiftUI für Aufbau und Layout eines Bereichs bekommt.
        private static let settleTime = Duration.milliseconds(1200)
        /// So lange bleibt ein vermessener Bereich stehen, damit das Skript den Bildschirm
        /// abbilden kann.
        private static let holdTime = Duration.milliseconds(900)
        /// Breite des Inhalts für die zweite Messung der Ordnerliste.
        private static let wideWidth: CGFloat = 1200
        /// So viel Platz darf rechts in der Tabelle frei bleiben, bevor sie als nicht gefüllt gilt.
        private static let fillTolerance: CGFloat = 24
        /// So weit darf eine gezeichnete Spalte von ihrer gesetzten Breite abweichen.
        private static let drawnTolerance: CGFloat = 4

        private struct Check {
            let window: NSWindow
            let output: URL
        }

        static func runIfRequested(model: SettingsModel, window: NSWindow?) {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment["LATCHFOLD_E2E_WINDOW_SNAPSHOTS"], let window else { return }
            let check = Check(window: window, output: URL(fileURLWithPath: path, isDirectory: true))
            let password = environment["LATCHFOLD_E2E_PASSWORD"] ?? ""
            Task {
                try? await Task.sleep(for: settleTime)
                report("gate", check, expectedRows: 0)
                model.gatePassword = password
                await model.unlock()
                for section in SettingsModel.Section.allCases where model.gate == .unlocked {
                    model.section = section
                    // Die eigene Regel hat drei Stufen mit allen Tasten: die breitesten Zeilen.
                    if section == .wrongPassword { await model.select(.custom) }
                    try? await Task.sleep(for: settleTime)
                    report(section.rawValue, check, expectedRows: expectedRows(in: section, model),
                           folders: section == .folders ? model.folders : nil)
                    try? await Task.sleep(for: holdTime)
                    if section == .wrongPassword { await model.select(.standard) }
                }
                await measureWide(model, check)
                await liftBlock(model, check, password: password)
                EndToEndHook.log("window check finished gate=\(model.gate) folders=\(model.folders.count)")
            }
        }

        /// Die Seitenleiste zeigt jeden Bereich, die Tabelle dazu jeden Ordner.
        private static func expectedRows(in section: SettingsModel.Section, _ model: SettingsModel) -> Int {
            SettingsModel.Section.allCases.count + (section == .folders ? model.folders.count : 0)
        }

        /// Die Ordnerliste im breiten Fenster: die Spalten müssen mitgehen.
        private static func measureWide(_ model: SettingsModel, _ check: Check) async {
            guard model.gate == .unlocked, let content = check.window.contentView else { return }
            model.section = .folders
            check.window.setContentSize(NSSize(width: wideWidth, height: content.frame.height))
            try? await Task.sleep(for: settleTime)
            report("folders-wide", check, expectedRows: expectedRows(in: .folders, model), folders: model.folders)
            try? await Task.sleep(for: holdTime)
        }

        /// "Sperre aufheben" für den ersten blockierten Ordner, mit dem Sheet und dem
        /// App-Passwort wie in der Oberfläche. Danach darf er weder blockiert noch offen sein.
        private static func liftBlock(_ model: SettingsModel, _ check: Check, password: String) async {
            guard let blocked = model.folders.first(where: { $0.state == .blocked }) else { return }
            model.requestUnblock(blocked.id)
            try? await Task.sleep(for: settleTime)
            let sheetShown = check.window.attachedSheet != nil
            await model.confirmReauthorization(password: password)
            let state = model.folders.first { $0.id == blocked.id }?.state
            EndToEndHook.log(
                sheetShown && state == .locked && model.pendingReauthorization == nil
                    ? "window ok unblock: \(blocked.name) is locked and no longer blocked"
                    : "window broken unblock: sheet=\(sheetShown) state=\(String(describing: state))"
            )
            try? await Task.sleep(for: settleTime)
            report("folders-unblocked", check, expectedRows: expectedRows(in: .folders, model), folders: model.folders)
        }

        private static func report(_ name: String, _ check: Check, expectedRows: Int, folders: [FolderSummary]? = nil) {
            let window = check.window
            guard let content = window.contentView, let frame = content.superview else { return }
            var problems = overflowing(in: content, limit: content.convert(content.bounds, to: nil))
            let rows = visibleRowCount(in: content)
            if rows < expectedRows {
                problems.append("\(rows) visible rows, expected \(expectedRows)")
            }
            if let folders {
                problems += folderTableProblems(in: content, folders: folders, name: name)
            }
            write(frame, to: check.output.appendingPathComponent("window-\(name).png"))
            EndToEndHook.log(
                problems.isEmpty
                    ? "window ok \(name) title=\(window.title) width=\(Int(content.frame.width))"
                    : "window broken \(name): \(problems.joined(separator: "; "))"
            )
        }

        private static func write(_ view: NSView, to url: URL) {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }

        /// Ansichten, die über den Inhalt des Fensters hinausragen. Was in einer Rollansicht
        /// liegt, darf höher sein als sie, aber nicht breiter: nach der Seite rollt hier nichts.
        private static func overflowing(in view: NSView, limit: NSRect) -> [String] {
            view.subviews.filter { !$0.isHidden }.flatMap { child -> [String] in
                let frame = child.convert(child.bounds, to: nil)
                if !limit.insetBy(dx: -1, dy: -1).contains(frame) {
                    return ["\(type(of: child)) \(frame) outside \(limit)"]
                }
                guard child is NSClipView else { return overflowing(in: child, limit: limit) }
                // Innerhalb der Rollansicht zählt nur noch die Breite.
                let column = NSRect(x: frame.minX, y: -.greatestFiniteMagnitude / 2, width: frame.width,
                                    height: .greatestFiniteMagnitude)
                return overflowing(in: child, limit: column)
            }
        }

        /// Prüft die Ordnerliste: jede Zelle hat Platz für ihren Text, und die Spalten füllen
        /// die Tabelle. Gemessen wird, wo die Tabelle ihre Spalten wirklich zeichnet
        /// (`rect(ofColumn:)`). Die Breite in `NSTableColumn` allein genügt nicht: sie kann
        /// schon neu sein, während die Zellen noch in der alten Breite stehen.
        private static func folderTableProblems(in content: NSView, folders: [FolderSummary], name: String) -> [String] {
            guard let table = tables(in: content).first(where: { $0.numberOfColumns == 5 }),
                  let scroll = table.enclosingScrollView
            else { return ["the folder table is missing"] }
            let limit = FoldersSection.layout(for: folders, tableWidth: scroll.frame.width).locationCharacterLimit
            let rows = folders.map(FolderRowText.init)
            let titles = ["settings.folders.folder", "settings.folders.location", "settings.folders.state",
                          "settings.folders.size"].map { TextWidth.body(loc($0)) } + [0]
            let needed: [CGFloat] = [
                rows.map { FolderRowText.nameSymbolWidth + TextWidth.body($0.folder.name) }.max() ?? 0,
                rows.map { TextWidth.body($0.location(limit: limit)) }.max() ?? 0,
                rows.map { TextWidth.body($0.state) }.max() ?? 0,
                rows.map { TextWidth.body($0.size) }.max() ?? 0,
                rows.map(\.actionsWidth).max() ?? 0,
            ]
            let widths = table.tableColumns.map(\.width)
            var problems: [String] = []
            for (index, width) in widths.enumerated() {
                // Am Rand der Tabelle weicht die gezeichnete Spalte um wenige Punkte ab.
                let drawn = table.rect(ofColumn: index).width - table.intercellSpacing.width
                if abs(drawn - width) > drawnTolerance {
                    problems.append("column \(index + 1) is drawn \(Int(drawn)) pt wide, but set to \(Int(width)) pt")
                }
            }
            for (index, width) in widths.enumerated() {
                let wanted = max(needed[index], titles[index]) + FolderTableLayout.cellPadding
                if width < wanted {
                    problems.append("column \(index + 1) is \(Int(width)) pt wide, its content needs \(Int(wanted)) pt")
                }
            }
            let used = widths.reduce(0, +) + CGFloat(widths.count) * table.intercellSpacing.width
            let visible = table.visibleRect.width
            if used < visible - fillTolerance {
                problems.append("columns use \(Int(used)) of \(Int(visible)) pt, the table is not filled")
            }
            EndToEndHook.log(
                "table \(name): visible=\(Int(visible)) used=\(Int(used)) columns=\(widths.map { Int($0) }) "
                    + "content=\(needed.map { Int($0) }) spacing=\(Int(table.intercellSpacing.width)) "
                    + "table=\(Int(table.frame.width)) scroll=\(Int(scroll.frame.width))"
            )
            return problems
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables(in:))
        }

        /// Zeilen aller Listen und Tabellen, die im sichtbaren Teil des Fensters liegen.
        private static func visibleRowCount(in view: NSView) -> Int {
            tables(in: view).map { $0.rows(in: $0.visibleRect).length }.reduce(0, +)
        }
    }
#endif
