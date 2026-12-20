import AppKit

/// Das Hauptmenü, sichtbar nur solange ein Fenster offen ist. Ohne das Menü "Bearbeiten"
/// gäbe es in den Passwortfeldern kein Einsetzen per Tastatur.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(title: "LatchFold", items: [
            item("menu.app.about", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("menu.app.hide", #selector(NSApplication.hide(_:)), key: "h"),
            .separator(),
            item("menu.app.quit", #selector(NSApplication.terminate(_:)), key: "q"),
        ]))
        main.addItem(submenu(title: loc("menu.edit"), items: [
            item("menu.edit.undo", Selector(("undo:")), key: "z"),
            item("menu.edit.redo", Selector(("redo:")), key: "Z"),
            .separator(),
            item("menu.edit.cut", #selector(NSText.cut(_:)), key: "x"),
            item("menu.edit.copy", #selector(NSText.copy(_:)), key: "c"),
            item("menu.edit.paste", #selector(NSText.paste(_:)), key: "v"),
            item("menu.edit.selectAll", #selector(NSText.selectAll(_:)), key: "a"),
        ]))
        main.addItem(submenu(title: loc("menu.window"), items: [
            item("menu.window.close", #selector(NSWindow.performClose(_:)), key: "w"),
            item("menu.window.minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"),
        ]))
        return main
    }

    private static func submenu(title: String, items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem()
        holder.submenu = menu
        return holder
    }

    private static func item(_ key: String, _ action: Selector, key equivalent: String = "") -> NSMenuItem {
        NSMenuItem(title: loc(key), action: action, keyEquivalent: equivalent)
    }
}
