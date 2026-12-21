import Foundation

/// Ordner, in denen während eines Vorgangs Klartext liegt oder an denen er eingehängt wird:
/// die Kopie beim Entschützen, der Ordner des entstehenden Pakets, jeder Einhängepunkt und
/// die Wurzel eines frisch angelegten Volumes.
///
/// Sie sind vom ersten Augenblick an nur für den Besitzer offen. Mit den Rechten, die ein
/// neuer Ordner sonst bekommt (0755), könnte jedes andere Konto den Klartext lesen, bis die
/// Rechte des Originals gesetzt sind, und nach einem Absturz bis zum nächsten Start. Die
/// Rechte des Originals kommen deshalb immer zuletzt, siehe `RootAttributes`: sind sie
/// weiter, öffnet erst dieser Schritt den Ordner.
enum PrivateDirectory {
    /// Rechte 0700 und keine Zugriffsliste.
    static let access = RootAttributes.Access(mode: 0o700, accessControlList: nil)

    /// Legt den Ordner mit Rechten 0700 an, in einem Aufruf: es gibt keinen Augenblick, in dem
    /// er weiter offen wäre. Wirft, wenn am Pfad schon etwas liegt oder der Ordner darüber fehlt.
    ///
    /// Die umask kann dem Aufruf Rechte nehmen, und der Ordner darüber kann eine Zugriffsliste
    /// vererben, die andere Konten einlässt. Beides wird danach am noch leeren Ordner berichtigt
    /// und geprüft.
    static func create(at url: URL) throws {
        // In der Schreibweise, in der auch `FileManager` den Namen anlegen würde.
        try SystemCall.check(Int(url.withUnsafeFileSystemRepresentation { mkdir($0, access.mode) }))
        try close(url)
    }

    /// Setzt Rechte 0700 ohne Zugriffsliste an einen vorhandenen Ordner und prüft es. Für die
    /// Wurzel eines frisch angelegten Volumes, bevor Inhalt hineinkommt.
    static func close(_ url: URL) throws {
        try access.apply(to: url)
    }
}
