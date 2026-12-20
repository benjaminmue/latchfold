import CoreGraphics

/// Spaltenbreiten der Ordnerliste in den Einstellungen.
///
/// Die Tabelle von SwiftUI legt Spalten in ihrer Wunschbreite an und lässt sie beim Verbreitern
/// des Fensters stehen. Darum rechnet diese Stelle die Breiten aus der Breite der Tabelle:
/// Zustand, Grösse und Aktionen bekommen, was ihr breitester Inhalt braucht, Ordner und Ort
/// teilen sich den Rest. So ist nichts abgeschnitten, und die Tabelle füllt das Fenster.
public struct FolderTableLayout: Equatable, Sendable {
    /// Rand links und rechts in einer Zelle, zusammen.
    public static let cellPadding: CGFloat = 20
    /// Abstand, den die Tabelle jeder der fünf Spalten mitgibt.
    static let columnSpacing: CGFloat = 17
    /// Rand der Tabelle links und rechts, zusammen.
    static let tableInset: CGFloat = 16
    /// Was die Tabelle neben den Spalten braucht.
    static let chrome = 5 * columnSpacing + tableInset
    /// Schmaler werden Ordner und Ort nie. Reicht der Platz nicht, lässt sich die Tabelle rollen.
    static let minimumFlexibleWidth: CGFloat = 100
    /// Anteil des Ordnernamens am Platz, den er sich mit dem Ort teilt.
    static let folderShare: CGFloat = 0.45
    /// Breite eines durchschnittlichen Zeichens im Ort, grosszügig gerechnet.
    static let characterWidth: CGFloat = 7.5

    public let folder: CGFloat
    public let location: CGFloat
    public let state: CGFloat
    public let size: CGFloat
    public let actions: CGFloat

    /// - Parameters:
    ///   - tableWidth: Breite der ganzen Tabelle.
    ///   - state: Breite des breitesten Textes in "Zustand", mit Spaltentitel.
    ///   - size: Breite des breitesten Textes in "Grösse", mit Spaltentitel.
    ///   - actions: Breite der Tasten am Ende der breitesten Zeile.
    public init(tableWidth: CGFloat, state: CGFloat, size: CGFloat, actions: CGFloat) {
        self.state = (state + Self.cellPadding).rounded(.up)
        self.size = (size + Self.cellPadding).rounded(.up)
        self.actions = (actions + Self.cellPadding).rounded(.up)
        let shared = max(
            tableWidth - Self.chrome - self.state - self.size - self.actions, 2 * Self.minimumFlexibleWidth
        )
        folder = max((shared * Self.folderShare).rounded(.down), Self.minimumFlexibleWidth)
        location = shared - folder
    }

    /// So viele Zeichen des Ortes haben in seiner Spalte Platz. Längere Pfade kürzt
    /// `DisplayPath.short` in der Mitte, bevor die Tabelle sie abschneiden müsste.
    public var locationCharacterLimit: Int {
        Int((location - Self.cellPadding) / Self.characterWidth)
    }
}
