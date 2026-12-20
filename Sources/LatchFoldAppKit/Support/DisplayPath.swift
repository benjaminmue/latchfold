import Foundation

/// Pfade, wie die Fenster sie zeigen: der Benutzerordner als `~`, lange Pfade in der Mitte gekürzt.
public enum DisplayPath {
    /// Länge, ab der ein Pfad gekürzt wird. Passt in die Untertitel von Assistent und Panel.
    public static let defaultLimit = 44

    /// `/Users/anna/Documents/Tax` wird zu `~/Documents/Tax`. Ist der Pfad danach länger als
    /// `limit`, bleiben der Anfang und so viele letzte Ordner stehen, wie Platz haben:
    /// `~/…/2026/Tax`. Passt auch der letzte Ordner allein nicht, wird sein Name in der Mitte
    /// gekürzt.
    public static func short(
        _ path: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        limit: Int = defaultLimit
    ) -> String {
        let abbreviated = abbreviatingHome(in: path, home: home)
        guard abbreviated.count > limit else { return abbreviated }
        var parts = abbreviated.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let head = abbreviated.hasPrefix("/") ? "" : parts.removeFirst()
        guard let last = parts.popLast() else { return truncatingMiddle(abbreviated, to: limit) }
        let prefix = head + "/…/"
        var tail = truncatingMiddle(last, to: max(limit - prefix.count, 1))
        while let next = parts.popLast(), prefix.count + next.count + 1 + tail.count <= limit {
            tail = next + "/" + tail
        }
        return prefix + tail
    }

    private static func abbreviatingHome(in path: String, home: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func truncatingMiddle(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let kept = max(limit - 1, 0)
        return text.prefix((kept + 1) / 2) + "…" + text.suffix(kept / 2)
    }
}
