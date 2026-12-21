import Foundation

/// Marke an einem Ordner, den LatchFold für einen Vorgang selbst angelegt hat.
///
/// Die Marke ist ein erweitertes Attribut mit der zufälligen Kennung des Vorgangs, die auch im
/// authentifizierten Journal steht. Sie wandert beim Umbenennen mit, liegt nicht zwischen den
/// Dateien des Benutzers und verschwindet am Ende des Vorgangs. Die Wiederherstellung löscht
/// einen Ordner nur rekursiv, wenn er die Marke ihres Vorgangs trägt, und löscht das Original
/// nur, wenn die Kopie am Ziel sie trägt. Ein Ordner, der bloss am erwarteten Pfad liegt,
/// genügt dafür nicht.
enum OperationMarker {
    static let attributeName = "ch.bebamu.latchfold.operation"

    static func set(_ id: UUID, on directory: URL) throws {
        let value = Array(id.uuidString.utf8)
        guard setxattr(directory.path, attributeName, value, value.count, 0, XATTR_NOFOLLOW) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    /// Ob `directory` ein echter Ordner mit genau dieser Marke ist. Einem symbolischen Link
    /// wird nicht gefolgt: ein Link auf einen markierten Ordner trägt die Marke nicht.
    static func isSet(_ id: UUID, on directory: URL) -> Bool {
        var status = stat()
        guard lstat(directory.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return false }
        let expected = Array(id.uuidString.utf8)
        // Ein Byte mehr als erwartet: ein längerer Wert fällt so auf, statt gekürzt zu passen.
        var value = [UInt8](repeating: 0, count: expected.count + 1)
        let length = getxattr(directory.path, attributeName, &value, value.count, 0, XATTR_NOFOLLOW)
        return length == expected.count && Array(value.prefix(length)) == expected
    }

    /// Nimmt die Marke wieder weg. Fehlt sie oder der Ordner, geschieht nichts.
    static func clear(from directory: URL) {
        removexattr(directory.path, attributeName, XATTR_NOFOLLOW)
    }
}
