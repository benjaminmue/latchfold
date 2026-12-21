import Foundation

/// Aufrufe des Systems, die ihren Fehler in `errno` melden.
enum SystemCall {
    /// Reicht das Ergebnis durch und wirft bei einem negativen den Fehler aus `errno`.
    @discardableResult
    static func check(_ result: Int) throws -> Int {
        guard result >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return result
    }

    /// `lstat`: einem symbolischen Link wird nicht gefolgt.
    static func status(of path: String) throws -> stat {
        var status = stat()
        try check(Int(lstat(path, &status)))
        return status
    }
}

/// Die erweiterten Attribute eines Eintrags. Einem symbolischen Link wird nicht gefolgt.
enum ExtendedAttributes {
    static func read(at path: String) throws -> [String: Data] {
        var names = [CChar](repeating: 0, count: max(try SystemCall.check(listxattr(path, nil, 0, XATTR_NOFOLLOW)), 1))
        let length = try SystemCall.check(listxattr(path, &names, names.count, XATTR_NOFOLLOW))
        var result: [String: Data] = [:]
        for name in names.prefix(length).split(separator: 0).map({ String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }) {
            var value = [UInt8](repeating: 0, count: max(try SystemCall.check(getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)), 1))
            let size = try SystemCall.check(getxattr(path, name, &value, value.count, 0, XATTR_NOFOLLOW))
            result[name] = Data(value.prefix(size))
        }
        return result
    }
}

/// Die Zugriffsliste (ACL) eines Eintrags in der festen Form des Systems (`acl_copy_ext`),
/// ohne Namen nachzuschlagen. Einem symbolischen Link wird nicht gefolgt.
enum AccessControlList {
    /// `nil` steht für: keine Liste.
    static func read(at path: String) -> Data? {
        guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var external = [UInt8](repeating: 0, count: max(acl_size(list), 0))
        let length = acl_copy_ext(&external, list, external.count)
        return Data(external.prefix(max(length, 0)))
    }

    /// Setzt genau diese Liste. `nil` nimmt eine vorhandene weg. Wirft, wenn `external` nicht
    /// die Form des Systems hat.
    static func write(_ external: Data?, at path: String) throws {
        let list = if let external {
            external.withUnsafeBytes { acl_copy_int($0.baseAddress) }
        } else {
            acl_init(0)
        }
        guard let list else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        try SystemCall.check(Int(acl_set_link_np(path, ACL_TYPE_EXTENDED, list)))
    }
}

/// Was der gesperrte Ordner selbst trägt, nicht sein Inhalt: Rechte, Zugriffsliste, Flags und
/// erweiterte Attribute.
///
/// Der Inhalt behält seine Metadaten durch das Kopieren. Die Wurzel des Volumes und der beim
/// Entschützen neu angelegte Ordner trügen ohne diesen Schritt nichts davon: gemessen kam ein
/// Ordner mit Rechten 0750, eigener Zugriffsliste und eigenem Attribut mit 0755 und ohne beides
/// zurück. Andere Konten könnten einen Ordner mit 0700 dann betreten, solange er entsperrt ist
/// und nachdem der Schutz aufgehoben wurde.
///
/// Beim Sperren liest LatchFold die Werte am Original und setzt sie an die Wurzel des Volumes.
/// Sie liegen damit im verschlüsselten Image: entsperrt trägt sie der eingehängte Ordner, beim
/// Entschützen wandern sie von dort an den wiederhergestellten Ordner.
///
/// Bewusst nicht übernommen:
/// - Besitzer und Gruppe. LatchFold ändert nie einen Besitzer. Der Ordner gehört danach dem
///   Benutzer, der ihn gesperrt hat, und der Gruppe, die das System einem neuen Ordner gibt.
/// - Die Bits setuid und setgid. An einem Ordner bewirken sie unter macOS nichts, und das
///   System kann sie beim Setzen verweigern.
/// - Flags ausser `carriedFlags`. Ein unveränderlicher Ordner (`uchg`, `uappnd`) lässt sich
///   nicht löschen und damit gar nicht sperren, die übrigen Flags vergibt nur das System.
/// - Die Attribute in `excludedNames`.
/// - Die Marke für ein eigenes Icon in der Finder-Information. Sie folgt dem, was am Ziel
///   liegt: am Volume dem Icon von LatchFold, am Ordner der Datei `Icon\r`.
struct RootAttributes: Equatable, Sendable {
    /// Wer den Ordner betreten darf. Diese beiden Werte können auch den Besitzer am Schreiben
    /// hindern und kommen deshalb immer zuletzt an ein Ziel.
    struct Access: Codable, Equatable, Sendable {
        /// Die Bits aus `modeMask`.
        var mode: UInt16
        /// In der Form von `AccessControlList`, `nil` ohne Liste.
        var accessControlList: Data?

        static func read(at url: URL) throws -> Access {
            Access(
                mode: UInt16(try SystemCall.status(of: url.path).st_mode & RootAttributes.modeMask),
                accessControlList: AccessControlList.read(at: url.path)
            )
        }

        /// Setzt die Rechte, dann die Liste, und prüft, dass beides steht. Was schon stimmt,
        /// wird nicht noch einmal gesetzt: der Aufruf lässt sich nach einem Absturz wiederholen,
        /// auch wenn die Liste weitere Änderungen verbietet.
        func apply(to url: URL) throws {
            let present = try Self.read(at: url)
            if present.mode != mode {
                try SystemCall.check(Int(chmod(url.path, mode_t(mode))))
            }
            if present.accessControlList != accessControlList {
                try AccessControlList.write(accessControlList, at: url.path)
            }
            guard try Self.read(at: url) == self else {
                throw VaultError.verificationFailed(relativePath: RootAttributes.relativePath)
            }
        }
    }

    /// Lesen, Schreiben und Betreten für Besitzer, Gruppe und alle anderen, dazu das Sticky-Bit.
    static let modeMask: mode_t = 0o1777
    /// `hidden` und `nodump`. Ein versteckter Ordner bleibt versteckt, auch entsperrt: das
    /// Volume erscheint dann in Finder so wenig wie vorher der Ordner. Erreichbar bleibt er
    /// über seinen Pfad und über LatchFold.
    static let carriedFlags = UInt32(UF_HIDDEN | UF_NODUMP)
    /// Attribute, die nicht mitwandern: die Marke eines laufenden Vorgangs von LatchFold und
    /// zwei, die nur das System vergibt und die ein Programm nicht setzen kann.
    static let excludedNames: Set<String> = [OperationMarker.attributeName, "com.apple.provenance", "com.apple.macl"]
    /// Unter diesem Pfad meldet ein Vergleich, dass die Wurzel selbst abweicht.
    static let relativePath = "."

    var access: Access
    /// Die Bits aus `carriedFlags`.
    var flags: UInt32
    /// Ohne `excludedNames`, die Finder-Information ohne die Marke für ein eigenes Icon.
    var extended: [String: Data]

    /// Wirft, wenn es `url` nicht gibt oder sich ein Attribut nicht lesen lässt.
    static func read(at url: URL) throws -> RootAttributes {
        RootAttributes(
            access: try Access.read(at: url),
            flags: try SystemCall.status(of: url.path).st_flags & carriedFlags,
            extended: carried(try ExtendedAttributes.read(at: url.path))
        )
    }

    /// Setzt alles an `url` und prüft es: zuerst Attribute und Flags, zuletzt Rechte und Liste.
    func apply(to url: URL) throws {
        try applyMarks(to: url)
        try access.apply(to: url)
    }

    /// Setzt Attribute und Flags, aber weder Rechte noch Liste: danach kann LatchFold am
    /// Ordner noch schreiben. Was `url` sonst an Attributen trägt, verschwindet, ausser
    /// `excludedNames` und der Marke für ein eigenes Icon.
    func applyMarks(to url: URL) throws {
        let path = url.path
        let hasCustomIcon = FinderInfo.hasCustomIcon(at: url)
        let present = Self.carried(try ExtendedAttributes.read(at: path))
        for name in present.keys where extended[name] == nil {
            try SystemCall.check(Int(removexattr(path, name, XATTR_NOFOLLOW)))
        }
        for (name, value) in extended where present[name] != value {
            try SystemCall.check(Int(setxattr(path, name, [UInt8](value), value.count, 0, XATTR_NOFOLLOW)))
        }
        if FinderInfo.hasCustomIcon(at: url) != hasCustomIcon {
            try FinderInfo.setHasCustomIcon(hasCustomIcon, at: url)
        }

        let presentFlags = try SystemCall.status(of: path).st_flags
        let wantedFlags = presentFlags & ~Self.carriedFlags | flags
        if wantedFlags != presentFlags {
            try SystemCall.check(Int(lchflags(path, wantedFlags)))
        }
        let applied = try Self.read(at: url)
        guard applied.flags == flags, applied.extended == extended else {
            throw VaultError.verificationFailed(relativePath: Self.relativePath)
        }
    }

    /// Macht einen Ordner löschbar, der gleich gelöscht wird: der Besitzer darf darin wieder
    /// alles, eine Zugriffsliste fällt weg. Ohne das bliebe der Inhalt eines Ordners mit
    /// Rechten 0555 stehen.
    static func liftRestrictions(from url: URL) {
        chmod(url.path, S_IRWXU)
        try? AccessControlList.write(nil, at: url.path)
    }

    private static func carried(_ attributes: [String: Data]) -> [String: Data] {
        var carried = attributes.filter { !excludedNames.contains($0.key) }
        if let info = carried[FinderInfo.attributeName] {
            carried[FinderInfo.attributeName] = FinderInfo.withoutCustomIcon(info)
        }
        return carried
    }
}
