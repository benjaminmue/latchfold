import Foundation

/// Die eine Schreibweise für den Pfad eines geschützten Ordners.
///
/// Derselbe Ordner ist über mehrere Pfade erreichbar: mit `.` und `..`, mit doppelten
/// Schrägstrichen und über symbolische Links, etwa `/tmp` für `/private/tmp`. Register, Pakete
/// und eingehende Aufträge vergleichen Pfade als Text. Darum geht jeder Pfad zuerst hier
/// durch, beim Sperren genauso wie beim Nachschlagen.
public enum FolderPath {
    /// Der ganze Pfad, wie der Kernel ihn führt: ohne symbolische Links, also `/private/var`
    /// statt `/var`. Fällt auf die bereinigte Schreibweise zurück, wenn es den Pfad nicht gibt.
    public static func resolved(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return url.standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Bereinigt den Pfad und löst symbolische Links im umgebenden Ordner auf.
    ///
    /// Der letzte Teil bleibt, wie er ist: der Ordner selbst fehlt, solange er gesperrt ist,
    /// und ein symbolischer Link an seiner Stelle wird nie gesperrt. Gibt es den umgebenden
    /// Ordner nicht, etwa auf einem ausgeworfenen Laufwerk, bleibt es beim bereinigten Pfad.
    public static func canonical(_ path: String) -> String {
        let cleaned = URL(fileURLWithPath: path).standardizedFileURL
        guard cleaned.path != "/" else { return cleaned.path }
        return (resolved(cleaned.deletingLastPathComponent()) as NSString)
            .appendingPathComponent(cleaned.lastPathComponent)
    }

    /// Dasselbe für eine URL.
    public static func canonical(_ url: URL) -> URL {
        URL(fileURLWithPath: canonical(url.path), isDirectory: true)
    }
}
