import Foundation

/// Warum sich ein Eintrag nicht löschen lässt, in der Form, die die Oberfläche benennt.
public enum RemovalObstacle: String, Equatable, Sendable, CaseIterable {
    /// Der Eintrag trägt ein Flag, das Ändern und Löschen verbietet. Finder zeigt `uchg` in
    /// "Informationen" als "Geschützt".
    case locked
    /// Ein Ordner, in dem sein Besitzer nichts löschen darf: ohne Schreibrecht oder ohne das
    /// Recht, ihn zu betreten.
    case readOnly
    /// Löschen ist anders verboten: durch eine Zugriffsliste, durch das Sticky-Bit des Ordners
    /// darüber bei einem fremden Besitzer, oder durch den Ordner, in dem der Ordner liegt.
    case protected
}

/// Prüft vor dem Sperren, ob sich ein Ordner mit allem darin nachher löschen lässt.
///
/// Das Sperren löscht das Original erst, wenn die verschlüsselte Kopie fertig ist. Liesse
/// macOS das dann nicht zu, stünde der Klartext neben dem Paket. LatchFold hebt den Schutz,
/// den der Benutzer auf einen Eintrag gelegt hat, nicht selbst auf, sondern sperrt einen
/// solchen Ordner gar nicht erst.
///
/// Gefragt wird der Kernel: `faccessat` mit `_DELETE_OK` (`<sys/unistd.h>`, "delete file /
/// delete directory") beantwortet für einen Eintrag genau das, was `unlink`, `rmdir` und
/// `rename` prüfen, mit Flags, Rechten des Ordners darüber, Zugriffslisten beider und dem
/// Sticky-Bit. `AT_SYMLINK_NOFOLLOW` (`<sys/fcntl.h>`) fragt nach dem Link, nicht nach
/// seinem Ziel. Daneben stehen zwei Regeln ausgeschrieben, damit sie einen Grund nennen und
/// sich ohne ein zweites Konto prüfen lassen: die Flags aus `blockingFlags` und das
/// Sticky-Bit.
///
/// Eine Ausnahme gilt für das, was der Ordner selbst trägt. Seine Rechte und seine
/// Zugriffsliste setzt LatchFold vor dem Löschen zurück, siehe
/// `RootAttributes.liftRestrictions`, und sie stehen im Image und kommen von dort zurück.
/// Ein Ordner mit Rechten 0555 lässt sich deshalb sperren. Verbietet der Kernel das Löschen
/// eines Eintrags direkt im Ordner, zählt darum nur, was das Zurücksetzen nicht behebt: die
/// eigene Zugriffsliste des Eintrags und ein fremder Besitzer des Ordners.
///
/// Was bleibt: die Antwort gilt für den Augenblick der Frage. Ändert sich danach etwas im
/// Ordner, fällt das am Zustand auf, siehe `TreeFingerprint`. Was sich ausserhalb ändert
/// oder was der Kernel erst beim Löschen selbst verweigert, endet in
/// `VaultError.originalRemains`.
struct RemovalCheck: Sendable {
    struct Finding: Equatable, Sendable {
        /// Relativ zum Ordner, `RootAttributes.relativePath` für den Ordner selbst.
        let relativePath: String
        let obstacle: RemovalObstacle
    }

    /// Flags aus `<sys/stat.h>`, mit denen sich ein Eintrag nicht löschen lässt, und ein
    /// Ordner nichts aus sich löschen lässt: `uchg`, `uappnd`, `schg`, `sappnd` und
    /// `SF_NOUNLINK`.
    static let blockingFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_NOUNLINK)

    /// Für wen gefragt wird. Die Frage an den Kernel gilt immer dem laufenden Benutzer, der
    /// Wert zählt für das Sticky-Bit und den Besitzer des Ordners. Tests setzen einen anderen.
    var user = getuid()

    /// Der erste Eintrag in fester Reihenfolge, der sich nicht löschen liesse, zuerst der
    /// Ordner selbst. `nil`, wenn nichts im Weg steht.
    ///
    /// - Parameter entries: Pfade relativ zu `root`, wie `TreeManifest` sie führt.
    func firstObstacle(in root: URL, entries: some Sequence<String>) throws -> Finding? {
        let itself = RootAttributes.relativePath
        let parent = root.deletingLastPathComponent().path
        if let own = try ownObstacle(at: root.path, in: parent) {
            return Finding(relativePath: itself, obstacle: own)
        }
        // Der Ordner wird umbenannt und zuletzt gelöscht. Beides ändert den Ordner darüber,
        // und dort entsteht auch das Paket.
        guard Self.allows(_DELETE_OK, at: root.path), Self.obstacleOfDirectory(at: parent) == nil else {
            return Finding(relativePath: itself, obstacle: .protected)
        }
        let liftable = try SystemCall.status(of: root.path).st_uid == user
        for relativePath in entries.sorted() {
            let path = root.path + "/" + relativePath
            let above = (relativePath as NSString).deletingLastPathComponent
            let directory = above.isEmpty ? root.path : root.path + "/" + above
            if let own = try ownObstacle(at: path, in: directory) {
                return Finding(relativePath: relativePath, obstacle: own)
            }
            if Self.allows(_DELETE_OK, at: path) { continue }
            // Direkt im Ordner: was an dessen Rechten und Liste liegt, behebt das Zurücksetzen.
            if above.isEmpty, liftable {
                guard AccessControlList.deniesDelete(at: path) else { continue }
                return Finding(relativePath: relativePath, obstacle: .protected)
            }
            // Meist liegt es am Ordner darüber. Dann hilft es, ihn zu nennen.
            if let cause = Self.obstacleOfDirectory(at: directory) {
                return Finding(relativePath: above.isEmpty ? itself : above, obstacle: cause)
            }
            return Finding(relativePath: relativePath, obstacle: .protected)
        }
        return nil
    }

    /// Die zwei ausgeschriebenen Regeln für den Eintrag `path` im Ordner `directory`: sein
    /// Flag und das Sticky-Bit des Ordners.
    private func ownObstacle(at path: String, in directory: String) throws -> RemovalObstacle? {
        let status = try SystemCall.status(of: path)
        if status.st_flags & Self.blockingFlags != 0 {
            return .locked
        }
        // In einem Ordner mit Sticky-Bit löscht nur, wem der Eintrag oder der Ordner gehört.
        let directoryStatus = try SystemCall.status(of: directory)
        let owned = user == 0 || status.st_uid == user || directoryStatus.st_uid == user
        return directoryStatus.st_mode & S_ISVTX != 0 && !owned ? .protected : nil
    }

    /// Warum sich aus dem Ordner `path` nichts löschen lässt: sein Besitzer darf darin nicht
    /// schreiben oder ihn nicht betreten, oder das Entfernen ist anders verboten. `_RMFILE_OK`
    /// steht in `<sys/unistd.h>` für "remove file from directory".
    private static func obstacleOfDirectory(at path: String) -> RemovalObstacle? {
        guard allows(W_OK | X_OK, at: path) else { return .readOnly }
        return allows(_RMFILE_OK, at: path) ? nil : .protected
    }

    /// Fragt den Kernel, ob der laufende Benutzer `access` an `path` hat. Einem symbolischen
    /// Link wird nicht gefolgt.
    static func allows(_ access: Int32, at path: String) -> Bool {
        faccessat(AT_FDCWD, path, access, AT_SYMLINK_NOFOLLOW) == 0
    }
}

extension AccessControlList {
    /// Ob die Liste des Eintrags einen Eintrag trägt, der `delete` verbietet, gleich für wen.
    /// Gelesen wird mit `acl_get_entry`, `acl_get_tag_type` und `acl_get_perm_np` aus
    /// `<sys/acl.h>`. Einem symbolischen Link wird nicht gefolgt.
    static func deniesDelete(at path: String) -> Bool {
        guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var entry: acl_entry_t?
        var position = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(list, position, &entry) == 0, let current = entry {
            position = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            var permissions: acl_permset_t?
            guard acl_get_tag_type(current, &tag) == 0, acl_get_permset(current, &permissions) == 0 else { continue }
            if tag == ACL_EXTENDED_DENY, acl_get_perm_np(permissions, ACL_DELETE) == 1 {
                return true
            }
        }
        return false
    }
}
