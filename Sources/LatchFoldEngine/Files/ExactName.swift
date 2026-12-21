import Foundation

/// Die Schreibweise eines Namens auf der Disk, Byte für Byte.
///
/// Ein Umlaut lässt sich als ein Zeichen schreiben (`ä`, zusammengesetzt) oder als Buchstabe mit
/// folgendem Trema (zerlegt). APFS behält, was beim Anlegen stand, und findet einen Eintrag
/// über beide Schreibweisen. `URL`, `FileManager` und die Argumente von `Process` zerlegen aber
/// jeden Namen, bevor er beim System ankommt. Was LatchFold über sie anlegt, hiesse danach
/// anders als das Original: derselbe Eintrag für Finder, ein umbenannter für `git` und für
/// jedes Programm, das Namen als Bytes vergleicht.
///
/// Darum merkt sich LatchFold die Schreibweise des Originals und setzt sie nach dem Anlegen
/// wieder. Die Aufrufe des Systems selbst (`rename`, `realpath`) reichen einen Swift-String
/// unverändert durch, ebenso `FileManager`, wenn er Namen auflistet.
enum ExactName {
    /// Der Name des Eintrags an `url`, wie er auf der Disk steht.
    ///
    /// Gibt es den Eintrag nicht, oder liegt dort inzwischen etwas, das anders heisst (ein
    /// symbolischer Link, dem `realpath` folgt), bleibt es beim Namen aus der URL.
    static func onDisk(_ url: URL) -> String {
        let given = url.lastPathComponent
        guard let resolved = realpath(url.path, nil) else { return given }
        defer { free(resolved) }
        let stored = (String(cString: resolved) as NSString).lastPathComponent
        // Swift vergleicht Strings nach ihrer Bedeutung: beide Schreibweisen sind gleich.
        return stored == given ? stored : given
    }

    /// Gibt dem Eintrag an `url` genau diese Schreibweise seines Namens.
    ///
    /// Geschieht nur, wenn `name` derselbe Name in anderer Schreibweise ist. `RENAME_EXCL`
    /// sorgt dafür, dass dabei nie ein anderer Eintrag ersetzt wird, auch nicht auf einem
    /// Dateisystem, das beide Schreibweisen als zwei Namen führt. Gelingt es nicht, bleibt
    /// der Name, wie er ist: der Eintrag ist über beide erreichbar.
    static func apply(_ name: String, to url: URL) {
        let stored = onDisk(url)
        guard name == url.lastPathComponent, !name.utf8.elementsEqual(stored.utf8) else { return }
        // Der alte Name in seinen Bytes: zwei Pfade aus denselben Bytes wären kein Umbenennen.
        let parent = url.deletingLastPathComponent().path + "/"
        _ = renamex_np(parent + stored, parent + name, UInt32(RENAME_EXCL))
    }
}
